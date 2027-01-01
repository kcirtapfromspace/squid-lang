# A persistent job queue

Implement a command-line program on a local Unix filesystem. Each invocation performs one action using the current working directory as the queue. It starts empty in a fresh directory. Choose your own file format. Read no stdin.

Arguments below are separate words except that TEXT is a single argument containing 1 to 200 printable ASCII characters, including possible spaces. WORKER is 1 to 20 ASCII letters, case sensitive. ID and SECONDS are positive decimal integers. NOW is a nonnegative decimal integer. There will be at most 1000000000 additions. Numeric arguments use ASCII digits without redundant leading zeros, at most 1000000000. Use only the supplied time.

* `add TEXT` appends a job and prints its ID. Issue consecutive integers from 1 in addition order, without reuse.
* `take WORKER SECONDS NOW` assigns WORKER the available job with the lowest ID. Print `ID TEXT`, or `EMPTY` if none is available. A job is available when unleased or when NOW is at least its lease expiry. A new lease replaces any previous one and expires at NOW plus SECONDS.
* `done ID WORKER NOW` removes the job and prints `OK` only if its latest lease belongs to WORKER and NOW is strictly before expiry. Otherwise report an error.
* `list NOW` prints all remaining jobs in increasing ID order, one per line. Print `ID READY TEXT` for available jobs and `ID WORKER EXPIRY TEXT` for the others. An empty list produces no output.

List never changes state. Times need not increase. All errors including unknown actions and invalid arguments print `ERR` and leave state unchanged. Use stdout, one LF after each line, single spaces between components, decimal numbers without padding and TEXT unchanged. Leave stderr empty and exit 0.

Concurrent actions must behave as if performed one at a time in some order respecting completed actions. Each state change must commit before any output. If a process is killed with SIGKILL at any point, its action must take effect completely or have no effect if still uncommitted. Earlier commits must survive and subsequent calls must work without manual cleanup. Assume reliable storage and no system power loss.

## Example 1

Calls in one directory
```
add "pack boxes"
take Eve 5 10
list 12
```
Combined output
```
1
1 pack boxes
1 Eve 15 pack boxes
```

## Example 2

Continuing there
```
done 1 Eve 15
take Sam 2 15
done 1 Sam 16
list 20
```
Combined output
```
ERR
1 pack boxes
OK
```
