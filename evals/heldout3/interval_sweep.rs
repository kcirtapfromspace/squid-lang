struct Rng {
    state: u64,
}

impl Rng {
    fn next_u64(&mut self) -> u64 {
        self.state = self.state.wrapping_add(0x9e3779b97f4a7c15);
        let mut z = self.state;
        z = (z ^ (z >> 30)).wrapping_mul(0xbf58476d1ce4e5b9);
        z = (z ^ (z >> 27)).wrapping_mul(0x94d049bb133111eb);
        z ^ (z >> 31)
    }

    fn next_range(&mut self, bound: i64) -> i64 {
        (self.next_u64() % (bound as u64)) as i64
    }
}

#[derive(Clone, Copy)]
struct Interval {
    start: i64,
    end: i64,
    demand: i64,
}

#[derive(Clone, Copy)]
struct Span {
    start: i64,
    end: i64,
}

#[derive(Clone, Copy)]
struct Event {
    pos: i64,
    delta: i64,
}

fn query_merged(merged: &[Span], q: i64) -> i64 {
    let mut lo = 0usize;
    let mut hi = merged.len();
    while lo < hi {
        let mid = lo + (hi - lo) / 2;
        if merged[mid].start <= q {
            lo = mid + 1;
        } else {
            hi = mid;
        }
    }
    if lo > 0 {
        let s = merged[lo - 1];
        if q < s.end {
            return s.end - s.start;
        }
    }
    0
}

fn parse_size(default_val: i64) -> i64 {
    std::env::args()
        .nth(1)
        .and_then(|s| s.parse::<i64>().ok())
        .unwrap_or(default_val)
}

fn main() {
    let mut n = parse_size(150000);
    if n < 1 {
        n = 1;
    }
    let horizon = n * 60;
    let mut rng = Rng {
        state: 0xa0761d6478bd642f ^ (n as u64),
    };

    let mut intervals = Vec::with_capacity(n as usize);
    let mut events = Vec::with_capacity((n * 2) as usize);

    for _ in 0..n {
        let start = rng.next_range(horizon);
        let dur = if rng.next_range(20) < 3 {
            25 + rng.next_range(96)
        } else {
            1 + rng.next_range(25)
        };
        let end = start + dur;
        let demand = 1 + rng.next_range(200);
        intervals.push(Interval { start, end, demand });
        events.push(Event {
            pos: start,
            delta: demand,
        });
        events.push(Event {
            pos: end,
            delta: -demand,
        });
    }

    intervals.sort_by(|a, b| a.start.cmp(&b.start).then(a.end.cmp(&b.end)));

    let mut merged = Vec::with_capacity((n / 2 + 1) as usize);
    let mut cur_start = intervals[0].start;
    let mut cur_end = intervals[0].end;
    let mut span_demand = intervals[0].demand;
    let mut max_span_demand = span_demand;
    for iv in &intervals[1..] {
        if iv.start <= cur_end {
            if iv.end > cur_end {
                cur_end = iv.end;
            }
            span_demand += iv.demand;
        } else {
            merged.push(Span {
                start: cur_start,
                end: cur_end,
            });
            if span_demand > max_span_demand {
                max_span_demand = span_demand;
            }
            cur_start = iv.start;
            cur_end = iv.end;
            span_demand = iv.demand;
        }
    }
    if span_demand > max_span_demand {
        max_span_demand = span_demand;
    }
    merged.push(Span {
        start: cur_start,
        end: cur_end,
    });

    let mut covered: i64 = 0;
    let mut max_span: i64 = 0;
    for s in &merged {
        let len = s.end - s.start;
        covered += len;
        if len > max_span {
            max_span = len;
        }
    }

    events.sort_by(|a, b| a.pos.cmp(&b.pos).then(a.delta.cmp(&b.delta)));

    let mut cur_bw: i64 = 0;
    let mut peak_bw: i64 = 0;
    let mut peak_transitions: i64 = 0;
    let mut prev_pos = events[0].pos;
    let mut integral: u64 = 0;
    let ev_len = events.len();

    for i in 0..ev_len {
        let ev = events[i];
        if ev.pos > prev_pos {
            let dt = (ev.pos - prev_pos) as u64;
            integral = integral.wrapping_add(dt.wrapping_mul(cur_bw as u64));
            prev_pos = ev.pos;
        }
        cur_bw += ev.delta;
        let at_group_end = i + 1 == ev_len || events[i + 1].pos != ev.pos;
        if at_group_end && cur_bw > peak_bw {
            peak_bw = cur_bw;
            peak_transitions += 1;
        }
    }

    let mut hits: i64 = 0;
    let mut hash: u64 = 0xcbf29ce484222325;
    for _ in 0..n {
        let q = rng.next_range(horizon + 400);
        let span_len = query_merged(&merged, q);
        if span_len > 0 {
            hits += 1;
            hash = (hash ^ (span_len as u64)).wrapping_mul(0x100000001b3);
        }
    }

    println!(
        "interval_sweep n={} merged={} covered={} max_span={} max_demand={} peak={} transitions={} hits={} integral={} hash={}",
        n,
        merged.len(),
        covered,
        max_span,
        max_span_demand,
        peak_bw,
        peak_transitions,
        hits,
        integral,
        hash
    );
}
