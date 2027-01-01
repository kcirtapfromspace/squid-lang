# Import a shipment file

Read bytes from stdin. Remove one UTF-8 BOM (EF BB BF) at the start. There is no header. Records end with LF or CRLF outside quotes or with EOF if any bytes remain. An empty file has no records. A blank line is one empty field. A lone CR is data.

Commas separate fields, including empty ones. A field starting with a double quote is quoted. Inside it, two consecutive quotes give one literal quote in the field value, a single quote closes the field, and all other bytes are data, including line endings unchanged. A closing quote must be followed by a separator, record end or EOF. Quotes elsewhere in unquoted fields are illegal. At the first syntax violation, reject the record and skip through the next LF or EOF ignoring quotes. EOF inside quotes rejects the unfinished record.

Number records from 1. For each rejected record write `ERR number reason` on stdout. Use the first applicable reason in this order.

* SYNTAX for a quoting violation
* UTF8 if the record is not valid UTF-8
* COUNT unless there are exactly three fields (id, label, quantity)
* ID unless id is one or more ASCII digits representing 1 through 2147483647
* QTY unless quantity is one or more ASCII digits optionally preceded by a minus sign, representing -2147483648 through 2147483647
* DUP if the numeric id was accepted before

Do not trim fields. Labels are unrestricted. For accepted records write `OK number id quantity label`. Use ordinary decimal numbers without leading zeros or negative zero. In the label replace each backslash with `\\`, CR with `\r` and LF with `\n`, leaving all other characters unchanged. Keep the space before an empty label.

Finish with `END accepted rejected` giving counts. Write UTF-8 lines ending in LF, leave stderr empty and exit 0.

## Example 1

Input
```
01,"Box, large",03
1,x,0
```
Output
```
OK 1 1 3 Box, large
ERR 2 DUP
END 1 1
```

## Example 2

Input
```
7,x
7,"two
rows",-4
```
Output
```
ERR 1 COUNT
OK 2 7 -4 two\nrows
END 1 1
```
