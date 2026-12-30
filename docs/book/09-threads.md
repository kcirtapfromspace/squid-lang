# Threads

Squid runs operating-system threads through `std/task`. Everything a thread uses is copied into it, so two threads
cannot write to the same variable at once. State that threads share goes through `Mutex`, `Channel` and `Event`, and
every function that uses them carries `!thread`.

## Starting work and waiting for it

`task.spawn` starts a new thread to run a closure and returns a `Task(T)`. `join` waits for that thread to finish and
gives back what the closure returned.

```squid
import "std/task"

fn count_errors(lines: Vec(str)) -> i64 {
    lines.count(|line| line.starts_with("ERROR"))
}

fn main() !io !alloc !thread {
    let morning = ["INFO start", "ERROR timeout", "INFO ok"]
    let evening = ["ERROR disk full", "ERROR retry failed", "INFO stop"]
    let a = task.spawn(|| count_errors(morning))
    let b = task.spawn(|| count_errors(evening))
    print("${a.join() + b.join()} errors")
}
```

```output
3 errors
```

Calling `join` on the same `Task` a second time returns the stored result again. Calling `join` from a thread on itself
stops the program. Until the first thread starts, Squid keeps reference counts with plain integer updates. `task.spawn`
switches counting to atomic operations once, before the new thread begins, so single-threaded programs pay nothing for
locking on counts.

When you have a list of independent items, `task.map` runs a function on each element across several threads and
returns the results in the original order.

```squid
import "std/task"

fn to_celsius(f: i64) -> i64 { (f - 32) * 5 / 9 }

fn main() !io !alloc !thread {
    let readings = [32, 68, 86, 212]
    let celsius = task.map(readings, |f| to_celsius(f))
    print(celsius)
}
```

```output
[0, 20, 30, 100]
```

`task.map` starts at most `min(task.cores(), xs.len())` worker threads, hands out indexes as each worker finishes an
item, and sorts the results back into input order.

## A thread gets copies

A closure captures values by copy, so a thread cannot change a variable that lives outside it. Trying to assign to a
captured variable is a compile error. Inside the thread, copying a captured list into a local variable lets the thread
sort or grow its own copy while the caller's list stays untouched.

```squid
import "std/task"

fn main() !io !alloc !thread {
    let readings = [24, 19, 27, 21, 25]
    let job = task.spawn(|| {
        let copy = readings
        copy.sort()
        copy[copy.len() / 2]
    })
    readings.push(30)
    print("median ${job.join()}, readings ${readings.len()}")
}
```

```output
median 24, readings 6
```

Underneath, both threads share the backing buffer until one of them writes to it. When `copy.sort()` or
`readings.push(30)` runs, it sees a count above one and allocates its own buffer before changing a byte. Because a
thread only ever writes to a buffer that it holds alone, data races on memory cannot be written.

## Sharing state with Mutex

When several threads must update the same state, put it in a `task.Mutex`. Unlike a list or a struct, copies of a
`Mutex` refer to the same lock and the same guarded value. `with` acquires the lock, passes the value as `mut` to a
closure, and releases the lock as soon as the closure leaves, whether by returning a value or through `?`.

```squid
import "std/task"

fn main() !io !alloc !thread {
    let total = task.Mutex.new(0)
    let batches = [[120, 80], [50, 150, 25], [75]]
    let workers = batches.map(|batch| task.spawn(|| {
        let sum = batch.fold(0, |acc, price| acc + price)
        total.with(|mut n| n += sum)
    }))
    for w in workers { w.join() }
    print("total ${total.get()}")
}
```

```output
total 500
```

`get` locks the mutex and returns a copy of the value; `set` locks it and replaces the value. Keep work inside `with`
short so other threads wait as little as possible. Asking for the same lock again on the same thread stops the program,
and a `Mutex` that holds a reference to itself through a struct or closure forms a cycle that is never freed.

## Between two locks

Keeping every access behind a `Mutex` does not stop a bug between two separate lock calls. Suppose `reserve` called
`let left = seats.get()`, checked `left >= want`, and then called `seats.set(left - want)`. Two threads could both
read `5` before either wrote back, both decide there is room for two seats, and leave `3` instead of `1`.

That mistake is not a data race. Every read and write happens inside the lock, so memory stays valid and no two threads
touch the same bytes at once. The fault is splitting a check and its update across two locks so another thread can step
in between. Put both steps inside one `with` call.

```squid
import "std/task"

fn reserve(seats: task.Mutex(i64), want: i64) !thread !alloc -> bool {
    seats.with(|mut left| {
        if left < want { return false }
        left -= want
        true
    })
}

fn main() !io !alloc !thread {
    let seats = task.Mutex.new(5)
    let buyers = [1, 2, 3, 4].map(|_| task.spawn(|| reserve(seats, 2)))
    let booked = buyers.count(|b| b.join())
    print("${booked} booked, ${seats.get()} left")
}
```

```output
2 booked, 1 left
```

Two locks taken in opposite orders by two threads can also wait for each other forever. `std/explore` checks small
models of concurrent steps for broken rules and deadlocks.

## Channels with a limit

`task.Channel.new(room)` makes a queue shared between threads that holds at most `room` values, from one up to sixteen
million. When the queue is full, `send` waits until a receiver removes an item, which keeps a fast producer from filling
memory. `close` stops further sends, so `send` returns `false`, while receivers keep reading what is already queued.
`receive` waits for the next item and returns `.none` once the channel is both closed and empty.

```squid
import "std/task"

fn main() !io !alloc !thread {
    let queue: task.Channel(i64) = task.Channel.new(2)
    let producer = task.spawn(|| {
        for amount in [14, 29, 8, 41, 18] { let _ = queue.send(amount) }
        queue.close()
    })
    let worker = task.spawn(|| {
        let total = 0
        while let .some(amount) = queue.receive() { total += amount }
        total
    })
    producer.join()
    print("processed ${worker.join()}")
}
```

```output
processed 110
```

`receive_within(seconds)` waits at most that many seconds and returns `.none` if nothing arrives in time or if the
channel is closed and empty.

## Events and stopping

`task.Event.new()` makes a one-shot signal shared by copies. `set` turns it on and wakes every thread waiting in
`wait(seconds)`. Once an event is set it stays set, so a thread that calls `wait` afterwards returns `true` at once.
`is_set` checks the flag without waiting.

```squid
import "std/task"

fn main() !io !alloc !thread {
    let stop = task.Event.new()
    let workers = [1, 2].map(|_| task.spawn(|| stop.wait(5.0)))
    stop.set()
    let stopped = workers.count(|w| w.join())
    print("${stopped} stopped")
}
```

```output
2 stopped
```

Closing a `Channel` tells worker loops that no more jobs will arrive; setting an `Event` tells background threads to
finish their current step and leave. Call `join` on every worker before `main` returns. A `Task` dropped without `join`
runs detached, and when `main` exits the process ends right away without waiting for detached threads to finish.

## How many threads

Each `task.spawn` creates a real operating-system thread with an 8 MB stack, not a lightweight coroutine. For work that
keeps the processor busy, `task.cores()` reports how many threads can run at once, and `task.map` starts at most that
many; starting dozens more adds scheduling cost and lock waiting without finishing sooner. For work that mostly waits on
sockets, files or timers, more threads than cores is fine, and a `Channel` with a limit keeps queued work bounded.

Next: [programs for the terminal](10-programs.md).
