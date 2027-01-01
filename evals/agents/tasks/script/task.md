# Run a script

Read a syntactically valid ASCII program from stdin. Lines are separated by LF, with optional final LF. Ignore blank lines but count all lines from 1. Each nonblank line contains one instruction below. Tokens are separated by one or more spaces, including around parentheses and operators. Leading and trailing spaces are optional. Names are case-sensitive sequences of letters excluding instruction keywords and call.

* `let name E` evaluates expression E and creates a variable in the current block. Redeclaring in that block is an error.
* `set name E` evaluates E and replaces the nearest visible binding's value.
* `print E` writes the value (decimal integer without padding or a leading plus or string contents) followed by LF to stdout.
* `if E` starts a block with an optional `else` block, closed by `end`. Execute only the selected branch.
* `while E` starts a block closed by `end`. Test before each iteration. Both condition forms require integers. Zero is false and every other integer is true.
* `fn name param ...` through `end` defines a top-level function with zero or more distinct parameters. Definitions precede other instructions and have unique names in a separate namespace. All functions are available throughout execution.
* `return E` inside a function immediately returns the value. Reaching its end without returning is an error on that end line.

Each block entry creates fresh local bindings which disappear on exit. Inner bindings may shadow outer ones. A call starts a function block with its parameters bound to argument values and the top-level block as its enclosing scope. Recursion is allowed. Reading or setting an undefined variable is an error.

Values are integers or strings. An expression is a name, a signed 64-bit integer literal (decimal digits with optional attached minus), a double-quoted string of printable ASCII excluding double quotes (no escapes), or one of these forms, nested freely.

* `( call name E ... )` evaluates zero or more arguments left to right then resolves and calls the named function. Unknown function or wrong argument count is an error.
* `( E op E )` evaluates left then right. Operators `+ - * /` perform signed 64-bit integer arithmetic. Division truncates toward zero. Division by zero and results outside -9223372036854775808 through 9223372036854775807 are errors. Two strings also support + for concatenation. `<` compares integers and `==` tests equality of two values of the same type. Comparisons produce 1 or 0. Other operand types are errors.

On the first runtime error, stop, keep prior output, write only `ERROR N` followed by LF to stderr (N is the offending instruction's line) and exit 2. Otherwise leave stderr empty and exit 0. Inputs need at most 100 simultaneous calls and 100 levels of syntactic nesting.

## Example 1

Input
```
fn twice x
  return ( x + x )
end
print ( call twice "hi" )
```
Output
```
hihi
```

## Example 2

Input
```
let a 2
while a
  print a
  set a ( a - 1 )
end
print missing
```
Output
```
2
1
```
Stderr (exit 2)
```
ERROR 6
```
