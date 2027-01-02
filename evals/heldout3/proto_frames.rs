const MAGIC0: u8 = 0x53;
const MAGIC1: u8 = 0x51;

const FT_HELLO: u8 = 1;
const FT_DATA: u8 = 2;
const FT_ACK: u8 = 3;
const FT_PING: u8 = 4;
const FT_CLOSE: u8 = 5;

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

fn make_crc_table() -> [u32; 256] {
    let mut table = [0u32; 256];
    for i in 0..256usize {
        let mut c = i as u32;
        for _ in 0..8 {
            if (c & 1) != 0 {
                c = 0xedb88320 ^ (c >> 1);
            } else {
                c >>= 1;
            }
        }
        table[i] = c;
    }
    table
}

fn crc_step(table: &[u32; 256], crc: u32, b: u8) -> u32 {
    let idx = ((crc ^ (b as u32)) & 0xff) as usize;
    table[idx] ^ (crc >> 8)
}

fn append_frame(
    stream: &mut Vec<u8>,
    table: &[u32; 256],
    ftype: u8,
    flags: u8,
    seq: i64,
    payload: &[u8],
    corrupt_byte: bool,
) {
    stream.push(MAGIC0);
    stream.push(MAGIC1);

    let plen = payload.len();
    let hdr: [u8; 6] = [
        ftype,
        flags,
        (seq & 0xff) as u8,
        ((seq >> 8) & 0xff) as u8,
        (plen & 0xff) as u8,
        ((plen >> 8) & 0xff) as u8,
    ];
    let mut crc: u32 = 0xffffffff;
    for &hb in &hdr {
        stream.push(hb);
        crc = crc_step(table, crc, hb);
    }

    let mask = ((seq & 0xff) ^ 0xa5) as u8;
    let masked = (flags & 1) != 0;
    let payload_start = stream.len();
    for &pb in payload {
        let b = if masked { pb ^ mask } else { pb };
        stream.push(b);
        crc = crc_step(table, crc, b);
    }

    if corrupt_byte && plen > 0 {
        let idx = payload_start + (plen / 2);
        stream[idx] ^= 0x40;
    }

    let final_crc = crc ^ 0xffffffff;
    stream.push((final_crc & 0xff) as u8);
    stream.push(((final_crc >> 8) & 0xff) as u8);
    stream.push(((final_crc >> 16) & 0xff) as u8);
    stream.push(((final_crc >> 24) & 0xff) as u8);
}

fn generate_stream(frame_count: i64, table: &[u32; 256]) -> Vec<u8> {
    let mut rng = Rng {
        state: 0x510e527fade682d1 ^ (frame_count as u64),
    };
    let mut stream = Vec::with_capacity((frame_count * 52) as usize);
    let mut payload = Vec::with_capacity(256);

    let mut state = 0i64;
    let mut seq = 0i64;
    let mut session_data = 0i64;

    for i in 0..frame_count {
        if i % 19 == 7 {
            let noise_len = 1 + rng.next_range(7);
            for _ in 0..noise_len {
                let nb = rng.next_range(256) as u8;
                stream.push(if nb == MAGIC0 { 0x2a } else { nb });
            }
        }

        let ftype;
        let mut flags: u8 = 0;
        let mut fseq = seq;
        payload.clear();

        if i % 47 == 13 {
            ftype = if state == 1 { FT_HELLO } else { FT_DATA };
            let plen = 4 + rng.next_range(12);
            for _ in 0..plen {
                payload.push(rng.next_range(256) as u8);
            }
        } else if state == 0 {
            ftype = FT_HELLO;
            fseq = rng.next_range(1000);
            seq = fseq;
            session_data = 0;
            state = 1;
        } else if state == 1 {
            if session_data >= 16 && rng.next_range(4) == 0 {
                ftype = FT_CLOSE;
                state = 2;
            } else {
                let roll = rng.next_range(10);
                if roll < 7 {
                    ftype = FT_DATA;
                    flags = rng.next_range(4) as u8;
                    let plen = 8 + rng.next_range(65);
                    for _ in 0..plen {
                        payload.push(rng.next_range(256) as u8);
                    }
                    if rng.next_range(25) == 0 {
                        seq = (seq + 2) & 0xffff;
                    }
                    fseq = seq;
                    seq = (seq + 1) & 0xffff;
                    session_data += 1;
                } else if roll < 9 {
                    ftype = FT_ACK;
                } else {
                    ftype = FT_PING;
                }
            }
        } else {
            ftype = FT_ACK;
            state = 0;
        }

        let corrupt = (i % 31 == 5) && !payload.is_empty();
        append_frame(&mut stream, table, ftype, flags, fseq, &payload, corrupt);
    }

    stream
}

enum ParseState {
    Sync0,
    Sync1,
    Header,
    Payload,
    Crc,
}

enum ConnState {
    Idle,
    Open,
    Closing,
}

struct ProtoParser {
    pstate: ParseState,
    cstate: ConnState,
    hdr: [u8; 6],
    hdr_pos: usize,
    payload: [u8; 256],
    pay_pos: usize,
    pay_len: usize,
    crc_pos: usize,
    crc_expected: u32,
    crc_running: u32,
    ftype: u8,
    flags: u8,
    seq: i64,
    expected_seq: i64,
    noise_bytes: i64,
    bad_crc: i64,
    bad_len: i64,
    proto_errs: i64,
    sessions: i64,
    clean_closes: i64,
    data_frames: i64,
    acks: i64,
    pings: i64,
    seq_gaps: i64,
    payload_bytes: i64,
    payload_hash: u64,
}

impl ProtoParser {
    fn new() -> Self {
        Self {
            pstate: ParseState::Sync0,
            cstate: ConnState::Idle,
            hdr: [0; 6],
            hdr_pos: 0,
            payload: [0; 256],
            pay_pos: 0,
            pay_len: 0,
            crc_pos: 0,
            crc_expected: 0,
            crc_running: 0xffffffff,
            ftype: 0,
            flags: 0,
            seq: 0,
            expected_seq: 0,
            noise_bytes: 0,
            bad_crc: 0,
            bad_len: 0,
            proto_errs: 0,
            sessions: 0,
            clean_closes: 0,
            data_frames: 0,
            acks: 0,
            pings: 0,
            seq_gaps: 0,
            payload_bytes: 0,
            payload_hash: 0xcbf29ce484222325,
        }
    }

    fn handle_frame(&mut self) {
        match self.cstate {
            ConnState::Idle => {
                if self.ftype == FT_HELLO {
                    self.cstate = ConnState::Open;
                    self.expected_seq = self.seq;
                    self.sessions += 1;
                } else if self.ftype == FT_PING {
                    self.pings += 1;
                } else {
                    self.proto_errs += 1;
                }
            }
            ConnState::Open => {
                if self.ftype == FT_DATA {
                    self.data_frames += 1;
                    self.payload_bytes += self.pay_len as i64;
                    if self.seq != self.expected_seq {
                        self.seq_gaps += 1;
                    }
                    self.expected_seq = (self.seq + 1) & 0xffff;
                    let masked = (self.flags & 1) != 0;
                    let mask = ((self.seq & 0xff) ^ 0xa5) as u8;
                    let urgent_mix: u64 = if (self.flags & 2) != 0 { 0x9e37 } else { 0x1337 };
                    let mut h = (self.payload_hash ^ (self.seq as u64) ^ urgent_mix)
                        .wrapping_mul(0x100000001b3);
                    for i in 0..self.pay_len {
                        let b = if masked {
                            self.payload[i] ^ mask
                        } else {
                            self.payload[i]
                        };
                        h = (h ^ (b as u64)).wrapping_mul(0x100000001b3);
                    }
                    self.payload_hash = h;
                } else if self.ftype == FT_ACK {
                    self.acks += 1;
                } else if self.ftype == FT_PING {
                    self.pings += 1;
                } else if self.ftype == FT_CLOSE {
                    self.cstate = ConnState::Closing;
                } else {
                    self.proto_errs += 1;
                }
            }
            ConnState::Closing => {
                if self.ftype == FT_ACK {
                    self.cstate = ConnState::Idle;
                    self.clean_closes += 1;
                } else if self.ftype == FT_HELLO {
                    self.cstate = ConnState::Open;
                    self.expected_seq = self.seq;
                    self.sessions += 1;
                } else {
                    self.proto_errs += 1;
                }
            }
        }
    }

    fn feed_slice(&mut self, stream: &[u8], start: usize, end: usize, table: &[u32; 256]) {
        for &b in &stream[start..end] {
            match self.pstate {
                ParseState::Sync0 => {
                    if b == MAGIC0 {
                        self.pstate = ParseState::Sync1;
                    } else {
                        self.noise_bytes += 1;
                    }
                }
                ParseState::Sync1 => {
                    if b == MAGIC1 {
                        self.pstate = ParseState::Header;
                        self.hdr_pos = 0;
                        self.crc_running = 0xffffffff;
                    } else if b == MAGIC0 {
                        self.noise_bytes += 1;
                    } else {
                        self.noise_bytes += 2;
                        self.pstate = ParseState::Sync0;
                    }
                }
                ParseState::Header => {
                    self.hdr[self.hdr_pos] = b;
                    self.crc_running = crc_step(table, self.crc_running, b);
                    self.hdr_pos += 1;
                    if self.hdr_pos == 6 {
                        self.ftype = self.hdr[0];
                        self.flags = self.hdr[1];
                        self.seq = (self.hdr[2] as i64) | ((self.hdr[3] as i64) << 8);
                        self.pay_len = (self.hdr[4] as usize) | ((self.hdr[5] as usize) << 8);
                        if self.pay_len > 256 {
                            self.bad_len += 1;
                            self.pstate = ParseState::Sync0;
                        } else if self.pay_len == 0 {
                            self.crc_pos = 0;
                            self.crc_expected = 0;
                            self.pstate = ParseState::Crc;
                        } else {
                            self.pay_pos = 0;
                            self.pstate = ParseState::Payload;
                        }
                    }
                }
                ParseState::Payload => {
                    self.payload[self.pay_pos] = b;
                    self.crc_running = crc_step(table, self.crc_running, b);
                    self.pay_pos += 1;
                    if self.pay_pos == self.pay_len {
                        self.crc_pos = 0;
                        self.crc_expected = 0;
                        self.pstate = ParseState::Crc;
                    }
                }
                ParseState::Crc => {
                    let shift = (self.crc_pos * 8) as u32;
                    self.crc_expected |= (b as u32) << shift;
                    self.crc_pos += 1;
                    if self.crc_pos == 4 {
                        if (self.crc_running ^ 0xffffffff) == self.crc_expected {
                            self.handle_frame();
                        } else {
                            self.bad_crc += 1;
                        }
                        self.pstate = ParseState::Sync0;
                    }
                }
            }
        }
    }
}

fn parse_size(default_val: i64) -> i64 {
    std::env::args()
        .nth(1)
        .and_then(|s| s.parse::<i64>().ok())
        .unwrap_or(default_val)
}

fn main() {
    let mut frames = parse_size(40_000);
    if frames < 10 {
        frames = 10;
    }
    let table = make_crc_table();
    let stream = generate_stream(frames, &table);
    let mut parser = ProtoParser::new();

    let mut pos = 0usize;
    let slen = stream.len();
    let mut chunk_rng = Rng {
        state: 0x9b05688c2b3e6c1f ^ (slen as u64),
    };
    while pos < slen {
        let step = (17 + chunk_rng.next_range(48)) as usize;
        let end = (pos + step).min(slen);
        parser.feed_slice(&stream, pos, end, &table);
        pos = end;
    }

    println!(
        "proto_frames frames={} bytes={} sessions={} closes={} data={} acks={} pings={} gaps={} bad_crc={} bad_len={} errs={} noise={} pay_bytes={} hash={}",
        frames,
        slen,
        parser.sessions,
        parser.clean_closes,
        parser.data_frames,
        parser.acks,
        parser.pings,
        parser.seq_gaps,
        parser.bad_crc,
        parser.bad_len,
        parser.proto_errs,
        parser.noise_bytes,
        parser.payload_bytes,
        parser.payload_hash
    );
}
