# Databases

Squid includes three database modules: `std/sqlite` for an embedded database in a file, `std/postgres` for a pooled
PostgreSQL client, and `std/redis` for Redis over TCP. Both SQL modules decode query rows directly into your structs and
carry `!db`; network databases carry `!net` as well.

## Opening SQLite and reading rows

`sqlite.open(path)` opens or creates a database file with foreign keys enabled, WAL journal mode, NORMAL synchronous
writes and a five-second busy timeout. `sqlite.memory()` opens a private in-memory database, which fits tests and
one-off jobs. `db.query<T>` matches SQL result columns to struct fields by name; omitted columns take the field's
default value, `Option` fields take `.none` on SQL `NULL`, and extra columns are ignored.

```squid
import "std/sqlite"

struct Book {
    id: i64
    title: str
    rating: Option(i64)
    in_stock: bool = true
}

fn main() !io !db !alloc -> Result(unit) {
    let db = sqlite.memory()?
    db.script("create table books(id integer primary key, title text not null, rating integer)")?
    let _ = db.exec("insert into books(title, rating) values (?, ?)", [.text("Dune"), .int(5)])?
    let _ = db.exec("insert into books(title, rating) values (?, ?)", [.text("Solaris"), .null])?
    let books = db.query<Book>("select id, title, rating from books order by id", [])?
    for b in books { print("${b.id}: ${b.title} rating=${b.rating} stock=${b.in_stock}") }
    .ok
}
```

```output
1: Dune rating=.some(5) stock=true
2: Solaris rating=.none stock=true
```

A `sqlite.Db` is a shared handle. Copies point to the same connection and an internal lock runs one statement at a time,
so an HTTP server can capture `db` into its handler threads without adding a `Mutex`. `query` also reads a single
scalar column such as `Vec(i64)`, and `query_one<T>` returns `Option(T)` for the first row. Integer columns that do not
fit the target field type fail with `DbError`, and invalid UTF-8 or NUL bytes become U+FFFD. Every `DbError` carries
the SQLite result `code`, the `message`, and the `sql` that failed.

## Parameters

Pass untrusted values through `?` placeholders and `sqlite.Param` variants (`.null`, `.int`, `.float`, `.text`, `.blob`)
instead of interpolating strings into SQL. `db.exec` runs one statement and returns the number of rows directly changed;
passing several semicolon-separated statements to `exec` or `query` returns an error, while `db.script` runs a
multi-statement script without parameters.

```squid
import "std/sqlite"

fn add_item(db: sqlite.Db, sku: str, note: Option(str)) !db !alloc -> Result(i64, sqlite.DbError) {
    let param = note.map(|s| sqlite.Param.text(s)) ?? .null
    let _ = db.exec("insert into items(sku, note) values (?, ?)", [.text(sku), param])?
    .ok(db.last_id())
}

fn main() !io !db !alloc -> Result(unit) {
    let db = sqlite.memory()?
    db.script("create table items(id integer primary key, sku text not null, note text)")?
    let a = add_item(db, "BOLT-4", .some("zinc"))?
    let b = add_item(db, "NUT-4", .none)?
    let updated = db.exec("update items set note = ? where id = ?", [.text("steel"), .int(b)])?
    let note = db.query_one<Option(str)>("select note from items where id = ?", [.int(b)])? ?? .none
    print("ids=${a},${b} updated=${updated} note=${note}")
    .ok
}
```

```output
ids=1,2 updated=1 note=.some("steel")
```

When multiple threads insert into the same `Db`, call `db.last_id()` inside a transaction so another writer cannot
insert between your `exec` and `last_id`.

## Transactions

`db.transaction` holds the connection lock for the whole closure, opens a SQLite `SAVEPOINT`, commits if the closure
returns `.ok`, and rolls back on `.err`. Because it uses savepoints, transactions may nest without breaking the outer
one. Leave manual `BEGIN`, `COMMIT` and `ROLLBACK` out of the closure.

Inside of `db.transaction`, another process can still write until the closure does so first. Where several processes read something and then write
what follows from it, such as a queue of jobs, take `db.write_transaction`. It waits for the turn to write before the closure begins, for five
seconds at most, and then gives an error without running it. It cannot stand inside of another transaction.

```squid
import "std/sqlite"

struct Account { name: str, balance: i64 }

fn transfer(db: sqlite.Db, from: str, to: str, amount: i64) !db !alloc -> Result(unit, sqlite.DbError) {
    db.transaction(|| {
        let _ = db.exec("update accounts set balance = balance + ? where name = ?", [.int(amount), .text(to)])?
        let _ = db.exec("update accounts set balance = balance - ? where name = ?", [.int(amount), .text(from)])?
        .ok
    })
}

fn main() !io !db !alloc -> Result(unit) {
    let db = sqlite.memory()?
    db.script("""
            create table accounts(name text primary key, balance integer not null check(balance >= 0));
            insert into accounts values ('checking', 100), ('savings', 50);
        """)?
    transfer(db, "checking", "savings", 30)?
    let over = transfer(db, "checking", "savings", 90)
    let rows = db.query<Account>("select name, balance from accounts order by name", [])?
    print("second_failed=${over.is_err()}")
    for a in rows { print("${a.name}: ${a.balance}") }
    .ok
}
```

```output
second_failed=true
checking: 70
savings: 80
```

In the second transfer, the credit to `savings` runs first and the debit on `checking` violates `balance >= 0`. The
rollback undoes the credit so `savings` stays at `80`.

## Migrations by hand

SQLite keeps an integer `PRAGMA user_version` in the database header, starting at zero. A migration function reads that
number inside a transaction, runs each missing step in order, and bumps `user_version` as it goes.

```squid
import "std/sqlite"

struct Ticket { id: i64, title: str, priority: i64 }

fn migrate(db: sqlite.Db) !db !alloc -> Result(unit, sqlite.DbError) {
    db.transaction(|| {
        let version = db.query_one<i64>("pragma user_version", [])? ?? 0
        if version < 1 {
            db.script("create table tickets(id integer primary key, title text not null)")?
            db.script("pragma user_version = 1")?
        }
        if version < 2 {
            db.script("alter table tickets add column priority integer not null default 1")?
            db.script("pragma user_version = 2")?
        }
        .ok
    })
}

fn main() !io !db !alloc -> Result(unit) {
    let db = sqlite.memory()?
    migrate(db)?
    migrate(db)?
    let _ = db.exec("insert into tickets(title) values (?)", [.text("fix cache")])?
    let v = db.query_one<i64>("pragma user_version", [])? ?? 0
    let row = db.query_one<Ticket>("select id, title, priority from tickets", [])?
    print("v${v} ${row}")
    .ok
}
```

```output
v2 .some(Ticket { id: 1, title: "fix cache", priority: 1 })
```

Calling `migrate` on startup every time is safe: once the file reaches version `2`, nothing runs.

## PostgreSQL

`std/postgres` mirrors `std/sqlite` over a thread-safe connection pool backed by `libpq`, so every call carries `!db`
and `!net`. Placeholders are `$1, $2, ...`, `postgres.Param` also includes `.bool` and `.bytes`, and `DbError` carries
a five-character SQLSTATE with `e.is_unique()` for code `"23505"`.

```squid
import "std/postgres"

pub struct Order { id: i64, sku: str, cents: i64 }

pub fn connect_and_list(url: str, sku: str, cents: i64) !db !net !alloc -> Result(Vec(Order), postgres.DbError) {
    let db = postgres.open_with(postgres.Options { url, connections: 8, timeout: 5.0 })?
    let added = db.exec("insert into orders(sku, cents) values ($1, $2)", [.text(sku), .int(cents)])
    match added {
        .ok(_) => {}
        .err(e) if e.is_unique() => {}
        .err(e) => return .err(e)
    }
    db.query<Order>("select id, sku, cents from orders where cents >= $1 order by id", [.int(100)])
}
```

Copies of `postgres.Db` share the pool, and `db.transaction` pins one connection to the current thread while nesting
through savepoints. `.int` binds as `bigint` and `.float` as `double precision`, so write `$1::int` when PostgreSQL
expects a 32-bit `integer`. Set `prepared: false` in `postgres.Options` when connecting through a transaction pooler
such as PgBouncer. For a remote server, pass `?sslmode=verify-full&sslrootcert=system` in the URL; `libpq` also honours
`PGHOST`, `PGPASSWORD` and `~/.pgpass`. `db.notify(channel, text)` and `db.listen(channel)` support PostgreSQL `LISTEN`
and `NOTIFY`.

## Redis

`std/redis` speaks RESP2 and RESP3 directly over `std/net`, so it needs `!net` and, without TLS, no C library. Unlike the SQL
handles, `redis.Client` keeps a buffered reader inside the struct and takes `mut self` on its methods; keep each client
on one thread and do not copy it.

```squid
import "std/redis"

pub fn cache_user(token: str, user: str) !net !alloc -> Result(Option(str), redis.RedisError) {
    let client = redis.connect(redis.Options { host: "127.0.0.1", port: 6379, timeout: 2.0 })?
    let _ = client.set("session:" + token, user, 3600)?
    match client.get("session:" + token)? {
        .bulk(data) => .ok(.some(str.from_utf8_lossy(data)))
        _ => .ok(.none)
    }
}
```

Commands return a `redis.Reply` enum covering `.null`, `.simple`, `.bulk`, `.int`, `.array` and the RESP3 types.
`client.command` runs any command by name, `client.pipeline` sends a batch before reading replies, and
`client.transaction` wraps a batch in `MULTI` and `EXEC`. For pub/sub, open a dedicated client, call `subscribe`, and
read messages with `receive`. Server errors set `RedisError.server` to `true` and leave the connection usable; after a
transport or protocol error, reconnect. Across a network set `tls: .some(net.Tls {})` in the options: the connection is
encrypted from the first byte, and the certificate and name of the server are checked.

Next: [in the browser](13-browser.md).
