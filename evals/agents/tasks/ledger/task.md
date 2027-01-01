# Account journal

Start with no accounts. Read ASCII lines from stdin, separated by LF, with an optional final LF. Each line is a command. Use exactly one space between words and no other whitespace. Names are case-sensitive sequences of 1 to 16 ASCII letters. An amount is one or more digits followed by a point and exactly two digits. Leading zeros are allowed. Amounts must be positive and at most 90000000000000.00. Balances must always be between zero and that limit inclusive.

* `open A` creates a new account with zero balance. Existing names are errors.
* `deposit A amount` credits A.
* `transfer A B amount` moves funds from A to B.
* `split A amount n B ...` moves the amount from A to exactly n recipients listed after n. Give each the integer quotient in cents, then one more cent to each of the first r recipients in order, where r is the remainder.
* `fee A rate` deducts the current balance times rate divided by 10000, rounded to the nearest cent with ties rounded up. The rate is in basis points.
* `balance A` prints the balance as ordinary decimal with exactly two fractional digits and no redundant leading zeros.

Within each individual operation, named accounts must be distinct and, except for open, must exist. n and rate are unsigned decimal integers (leading zeros allowed), respectively 1 through 100 and 0 through 10000.

At top level a line containing exactly `begin` starts a batch through the next exact `end` line. Execute its contents in order as a single command. Only open, deposit, transfer, split and fee are allowed inside. An invalid line anywhere or missing end invalidates the entire batch. Empty batches are valid.

For each top-level command except successful balance, print OK on success or ERR on any error, including unknown commands, wrong syntax and balance violations. A failed command leaves all accounts unchanged. Write each result to stdout followed by LF. Leave stderr empty and exit 0.

## Example 1

Input
```
open A
deposit A 1.50
fee A 100
balance A
```
Output
```
OK
OK
OK
1.48
```

## Example 2

Input
```
begin
open A
deposit A 2.00
end
transfer A B 1.00
balance A
```
Output
```
OK
ERR
2.00
```
