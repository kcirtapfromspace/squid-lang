.section __TEXT,__text,regular,pure_instructions
.build_version macos, 11, 0
.p2align 2

.equ INPUT_SIZE, 1048576
.equ OUTPUT_SIZE, 4194304
.equ READ_MAX_LO, 0xffff
.equ READ_MAX_HI, 0x000f
.equ O_RDONLY, 0x0000
.equ O_WRONLY_CREAT_TRUNC, 0x0601
.equ MODE_0644, 420
.equ ESC_TEXT, 0
.equ ESC_CODE, 1
.equ ESC_HREF, 2

.globl _main

// main allocates fixed buffers, converts the three locked fixtures, and exits.
_main:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!

    mov x19, #0

    movz x0, #0
    movk x0, #0x10, lsl #16
    bl _malloc
    cbz x0, main_alloc_fail
    adrp x9, g_in_buf@PAGE
    str x0, [x9, g_in_buf@PAGEOFF]

    movz x0, #0
    movk x0, #0x40, lsl #16
    bl _malloc
    cbz x0, main_alloc_fail
    adrp x9, g_out_buf@PAGE
    str x0, [x9, g_out_buf@PAGEOFF]

    movz x0, #0
    movk x0, #0x10, lsl #16
    bl _malloc
    cbz x0, main_alloc_fail
    adrp x9, g_para_buf@PAGE
    str x0, [x9, g_para_buf@PAGEOFF]

    adrp x0, path_hello_in@PAGE
    add x0, x0, path_hello_in@PAGEOFF
    adrp x1, path_hello_out@PAGE
    add x1, x1, path_hello_out@PAGEOFF
    adrp x2, path_hello_in_alt@PAGE
    add x2, x2, path_hello_in_alt@PAGEOFF
    adrp x3, path_hello_out_alt@PAGE
    add x3, x3, path_hello_out_alt@PAGEOFF
    bl process_file
    cbnz x0, main_exit_with_code

    adrp x0, path_full_in@PAGE
    add x0, x0, path_full_in@PAGEOFF
    adrp x1, path_full_out@PAGE
    add x1, x1, path_full_out@PAGEOFF
    adrp x2, path_full_in_alt@PAGE
    add x2, x2, path_full_in_alt@PAGEOFF
    adrp x3, path_full_out_alt@PAGE
    add x3, x3, path_full_out_alt@PAGEOFF
    bl process_file
    cbnz x0, main_exit_with_code

    adrp x0, path_edge_in@PAGE
    add x0, x0, path_edge_in@PAGEOFF
    adrp x1, path_edge_out@PAGE
    add x1, x1, path_edge_out@PAGEOFF
    adrp x2, path_edge_in_alt@PAGE
    add x2, x2, path_edge_in_alt@PAGEOFF
    adrp x3, path_edge_out_alt@PAGE
    add x3, x3, path_edge_out_alt@PAGEOFF
    bl process_file
    cbnz x0, main_exit_with_code

    mov x0, #0
    b main_exit_with_code

main_alloc_fail:
    mov x0, #3

main_exit_with_code:
    mov x19, x0

    adrp x9, g_para_buf@PAGE
    ldr x0, [x9, g_para_buf@PAGEOFF]
    cbz x0, main_skip_free_para
    bl _free
main_skip_free_para:
    adrp x9, g_out_buf@PAGE
    ldr x0, [x9, g_out_buf@PAGEOFF]
    cbz x0, main_skip_free_out
    bl _free
main_skip_free_out:
    adrp x9, g_in_buf@PAGE
    ldr x0, [x9, g_in_buf@PAGEOFF]
    cbz x0, main_skip_free_in
    bl _free
main_skip_free_in:
    mov x0, x19
    bl _exit

    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// process_file(root_in, root_out, alt_in, alt_out) -> status.
// Status 0 is success, 1 is read/open-input failure, 2 is output failure.
process_file:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!
    stp x25, x26, [sp, #-16]!

    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, x3

    mov x0, x19
    mov x1, #O_RDONLY
    mov x2, #0
    bl _open
    sxtw x23, w0
    cmp x23, #0
    b.ge process_open_root_ok

    mov x0, x21
    mov x1, #O_RDONLY
    mov x2, #0
    bl _open
    sxtw x23, w0
    cmp x23, #0
    b.lt process_input_fail
    mov x24, x22
    b process_read

process_open_root_ok:
    mov x24, x20

process_read:
    mov x0, x23
    adrp x9, g_in_buf@PAGE
    ldr x1, [x9, g_in_buf@PAGEOFF]
    movz x2, #READ_MAX_LO
    movk x2, #READ_MAX_HI, lsl #16
    bl _read
    mov x25, x0

    mov x0, x23
    bl _close

    cmp x25, #0
    b.lt process_input_fail

    adrp x9, g_in_len@PAGE
    str x25, [x9, g_in_len@PAGEOFF]

    bl convert

    mov x0, x24
    mov x1, #O_WRONLY_CREAT_TRUNC
    mov x2, #MODE_0644
    bl _open
    sxtw x23, w0
    cmp x23, #0
    b.lt process_output_fail
    mov x0, x23
    mov x1, #MODE_0644
    bl _fchmod

    adrp x9, g_out_len@PAGE
    ldr x25, [x9, g_out_len@PAGEOFF]
    mov x26, #0

process_write_loop:
    cmp x26, x25
    b.hs process_write_done
    mov x0, x23
    adrp x9, g_out_buf@PAGE
    ldr x1, [x9, g_out_buf@PAGEOFF]
    add x1, x1, x26
    sub x2, x25, x26
    bl _write
    cmp x0, #0
    b.le process_write_fail
    add x26, x26, x0
    b process_write_loop

process_write_done:
    mov x0, x23
    bl _close
    mov x0, #0
    b process_return

process_write_fail:
    mov x0, x23
    bl _close
process_output_fail:
    mov x0, #2
    b process_return

process_input_fail:
    mov x0, #1

process_return:
    ldp x25, x26, [sp], #16
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// convert reads g_in_buf/g_in_len and writes rendered HTML to g_out_buf.
convert:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!

    adrp x9, g_out_len@PAGE
    str xzr, [x9, g_out_len@PAGEOFF]
    adrp x9, g_para_len@PAGE
    str xzr, [x9, g_para_len@PAGEOFF]
    adrp x9, g_block_count@PAGE
    str xzr, [x9, g_block_count@PAGEOFF]
    adrp x9, g_in_para@PAGE
    str xzr, [x9, g_in_para@PAGEOFF]
    adrp x9, g_in_list@PAGE
    str xzr, [x9, g_in_list@PAGEOFF]
    adrp x9, g_in_code@PAGE
    str xzr, [x9, g_in_code@PAGEOFF]

    adrp x9, g_in_buf@PAGE
    ldr x19, [x9, g_in_buf@PAGEOFF]
    adrp x9, g_in_len@PAGE
    ldr x20, [x9, g_in_len@PAGEOFF]
    add x20, x19, x20
    mov x21, x19

convert_line_loop:
    cmp x21, x20
    b.hs convert_finish
    mov x22, x21

convert_find_lf:
    cmp x21, x20
    b.hs convert_have_line
    ldrb w23, [x21]
    cmp w23, #10
    b.eq convert_have_line
    add x21, x21, #1
    b convert_find_lf

convert_have_line:
    sub x1, x21, x22
    cbz x1, convert_process_line
    sub x9, x1, #1
    ldrb w10, [x22, x9]
    cmp w10, #13
    b.ne convert_process_line
    sub x1, x1, #1

convert_process_line:
    mov x0, x22
    bl process_line

    cmp x21, x20
    b.hs convert_finish
    add x21, x21, #1
    b convert_line_loop

convert_finish:
    bl finish_document

    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// process_line(ptr, len) applies the block parser state machine.
process_line:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!
    stp x25, x26, [sp, #-16]!

    mov x19, x0
    mov x20, x1

    adrp x9, g_in_code@PAGE
    ldr x10, [x9, g_in_code@PAGEOFF]
    cbz x10, line_not_code

    mov x0, x19
    mov x1, x20
    bl is_fence
    cbz x0, line_code_text

    adrp x0, str_pre_close@PAGE
    add x0, x0, str_pre_close@PAGEOFF
    bl append_cstr
    adrp x9, g_in_code@PAGE
    str xzr, [x9, g_in_code@PAGEOFF]
    b line_done

line_code_text:
    mov x0, x19
    mov x1, x20
    mov x2, #ESC_CODE
    bl append_escaped
    mov x0, #10
    bl append_char
    b line_done

line_not_code:
    cbnz x20, line_check_fence
    bl flush_para
    bl close_list
    b line_done

line_check_fence:
    mov x0, x19
    mov x1, x20
    bl is_fence
    cbz x0, line_check_header

    bl flush_para
    bl close_list
    bl start_block
    adrp x0, str_pre_open@PAGE
    add x0, x0, str_pre_open@PAGEOFF
    bl append_cstr
    mov x10, #1
    adrp x9, g_in_code@PAGE
    str x10, [x9, g_in_code@PAGEOFF]
    b line_done

line_check_header:
    mov x0, x19
    mov x1, x20
    bl header_level
    mov x21, x0
    cbz x21, line_check_list

    bl flush_para
    bl close_list
    bl start_block

    adrp x0, str_h_open@PAGE
    add x0, x0, str_h_open@PAGEOFF
    bl append_cstr
    add x0, x21, #'0'
    bl append_char
    adrp x0, str_gt@PAGE
    add x0, x0, str_gt@PAGEOFF
    bl append_cstr

    add x22, x21, #1
    mov x23, x20

line_header_trim:
    cmp x23, x22
    b.ls line_header_body
    sub x24, x23, #1
    ldrb w25, [x19, x24]
    cmp w25, #32
    b.eq line_header_trim_one
    cmp w25, #9
    b.eq line_header_trim_one
    b line_header_body

line_header_trim_one:
    sub x23, x23, #1
    b line_header_trim

line_header_body:
    add x0, x19, x22
    sub x1, x23, x22
    mov x2, #ESC_TEXT
    bl append_escaped

    adrp x0, str_h_close@PAGE
    add x0, x0, str_h_close@PAGEOFF
    bl append_cstr
    add x0, x21, #'0'
    bl append_char
    adrp x0, str_gt@PAGE
    add x0, x0, str_gt@PAGEOFF
    bl append_cstr
    b line_done

line_check_list:
    cmp x20, #2
    b.lo line_paragraph
    ldrb w9, [x19]
    cmp w9, #45
    b.ne line_paragraph
    ldrb w9, [x19, #1]
    cmp w9, #32
    b.ne line_paragraph

    bl flush_para
    bl ensure_list
    adrp x0, str_li_open@PAGE
    add x0, x0, str_li_open@PAGEOFF
    bl append_cstr
    add x0, x19, #2
    sub x1, x20, #2
    bl render_inline
    adrp x0, str_li_close@PAGE
    add x0, x0, str_li_close@PAGEOFF
    bl append_cstr
    b line_done

line_paragraph:
    bl close_list
    mov x0, x19
    mov x1, x20
    bl append_para_line

line_done:
    ldp x25, x26, [sp], #16
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

finish_document:
    stp x29, x30, [sp, #-16]!
    mov x29, sp

    adrp x9, g_in_code@PAGE
    ldr x10, [x9, g_in_code@PAGEOFF]
    cbz x10, finish_no_code
    adrp x0, str_pre_close@PAGE
    add x0, x0, str_pre_close@PAGEOFF
    bl append_cstr
    adrp x9, g_in_code@PAGE
    str xzr, [x9, g_in_code@PAGEOFF]

finish_no_code:
    bl flush_para
    bl close_list

    adrp x9, g_block_count@PAGE
    ldr x10, [x9, g_block_count@PAGEOFF]
    cbz x10, finish_done
    mov x0, #10
    bl append_char

finish_done:
    ldp x29, x30, [sp], #16
    ret

start_block:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!

    adrp x19, g_block_count@PAGE
    add x19, x19, g_block_count@PAGEOFF
    ldr x20, [x19]
    cbz x20, start_block_no_sep
    mov x0, #10
    bl append_char

start_block_no_sep:
    add x20, x20, #1
    str x20, [x19]

    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

flush_para:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!

    adrp x9, g_in_para@PAGE
    ldr x10, [x9, g_in_para@PAGEOFF]
    cbz x10, flush_para_done

    bl start_block
    adrp x0, str_p_open@PAGE
    add x0, x0, str_p_open@PAGEOFF
    bl append_cstr

    adrp x9, g_para_buf@PAGE
    ldr x19, [x9, g_para_buf@PAGEOFF]
    adrp x9, g_para_len@PAGE
    ldr x20, [x9, g_para_len@PAGEOFF]
    mov x0, x19
    mov x1, x20
    bl render_inline

    adrp x0, str_p_close@PAGE
    add x0, x0, str_p_close@PAGEOFF
    bl append_cstr

    adrp x9, g_in_para@PAGE
    str xzr, [x9, g_in_para@PAGEOFF]
    adrp x9, g_para_len@PAGE
    str xzr, [x9, g_para_len@PAGEOFF]

flush_para_done:
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

ensure_list:
    stp x29, x30, [sp, #-16]!
    mov x29, sp

    adrp x9, g_in_list@PAGE
    ldr x10, [x9, g_in_list@PAGEOFF]
    cbnz x10, ensure_list_done

    bl start_block
    adrp x0, str_ul_open@PAGE
    add x0, x0, str_ul_open@PAGEOFF
    bl append_cstr
    mov x10, #1
    adrp x9, g_in_list@PAGE
    str x10, [x9, g_in_list@PAGEOFF]

ensure_list_done:
    ldp x29, x30, [sp], #16
    ret

close_list:
    stp x29, x30, [sp, #-16]!
    mov x29, sp

    adrp x9, g_in_list@PAGE
    ldr x10, [x9, g_in_list@PAGEOFF]
    cbz x10, close_list_done

    adrp x0, str_ul_close@PAGE
    add x0, x0, str_ul_close@PAGEOFF
    bl append_cstr
    adrp x9, g_in_list@PAGE
    str xzr, [x9, g_in_list@PAGEOFF]

close_list_done:
    ldp x29, x30, [sp], #16
    ret

append_para_line:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!

    mov x19, x0
    mov x20, x1

    adrp x9, g_para_buf@PAGE
    ldr x21, [x9, g_para_buf@PAGEOFF]
    adrp x22, g_para_len@PAGE
    add x22, x22, g_para_len@PAGEOFF
    ldr x23, [x22]
    adrp x9, g_in_para@PAGE
    ldr x24, [x9, g_in_para@PAGEOFF]
    cbz x24, para_first_line

    mov w9, #32
    strb w9, [x21, x23]
    add x23, x23, #1
    add x0, x21, x23
    mov x1, x19
    mov x2, x20
    bl _memmove
    add x23, x23, x20
    str x23, [x22]
    b para_line_done

para_first_line:
    mov x0, x21
    mov x1, x19
    mov x2, x20
    bl _memmove
    str x20, [x22]
    mov x10, #1
    adrp x9, g_in_para@PAGE
    str x10, [x9, g_in_para@PAGEOFF]

para_line_done:
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// render_inline(ptr, len) renders code spans, bold spans, and links.
render_inline:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!
    stp x25, x26, [sp, #-16]!
    stp x27, x28, [sp, #-16]!

    mov x19, x0
    mov x20, x1
    mov x21, #0

inline_loop:
    cmp x21, x20
    b.hs inline_done
    ldrb w24, [x19, x21]

    cmp w24, #96
    b.ne inline_check_bold
    mov x0, x19
    mov x1, x20
    add x2, x21, #1
    mov x3, #96
    bl find_char
    mov x22, x0
    cmp x22, #0
    b.lt inline_check_bold

    adrp x0, str_code_open@PAGE
    add x0, x0, str_code_open@PAGEOFF
    bl append_cstr
    add x0, x19, x21
    add x0, x0, #1
    sub x1, x22, x21
    sub x1, x1, #1
    mov x2, #ESC_CODE
    bl append_escaped
    adrp x0, str_code_close@PAGE
    add x0, x0, str_code_close@PAGEOFF
    bl append_cstr
    add x21, x22, #1
    b inline_loop

inline_check_bold:
    cmp w24, #42
    b.ne inline_check_link
    add x9, x21, #1
    cmp x9, x20
    b.hs inline_check_link
    ldrb w10, [x19, x9]
    cmp w10, #42
    b.ne inline_check_link
    mov x0, x19
    mov x1, x20
    add x2, x21, #2
    bl find_double_star
    mov x22, x0
    cmp x22, #0
    b.lt inline_check_link

    adrp x0, str_strong_open@PAGE
    add x0, x0, str_strong_open@PAGEOFF
    bl append_cstr
    add x0, x19, x21
    add x0, x0, #2
    sub x1, x22, x21
    sub x1, x1, #2
    mov x2, #ESC_TEXT
    bl append_escaped
    adrp x0, str_strong_close@PAGE
    add x0, x0, str_strong_close@PAGEOFF
    bl append_cstr
    add x21, x22, #2
    b inline_loop

inline_check_link:
    cmp w24, #91
    b.ne inline_default

    mov x0, x19
    mov x1, x20
    mov x2, x21
    bl link_end
    mov x22, x0
    cmp x22, #0
    b.lt inline_malformed_link

    mov x0, x19
    mov x1, x20
    add x2, x21, #1
    mov x3, #93
    bl find_char
    mov x23, x0

    adrp x0, str_a_open@PAGE
    add x0, x0, str_a_open@PAGEOFF
    bl append_cstr
    add x0, x19, x23
    add x0, x0, #2
    sub x1, x22, x23
    sub x1, x1, #3
    mov x2, #ESC_HREF
    bl append_escaped
    adrp x0, str_a_mid@PAGE
    add x0, x0, str_a_mid@PAGEOFF
    bl append_cstr
    add x0, x19, x21
    add x0, x0, #1
    sub x1, x23, x21
    sub x1, x1, #1
    mov x2, #ESC_TEXT
    bl append_escaped
    adrp x0, str_a_close@PAGE
    add x0, x0, str_a_close@PAGEOFF
    bl append_cstr
    mov x21, x22
    b inline_loop

inline_malformed_link:
    mov x0, x19
    mov x1, x20
    add x2, x21, #1
    mov x3, #93
    bl find_char
    mov x22, x0
    cmp x22, #0
    b.lt inline_malformed_no_rb

    add x0, x19, x21
    sub x1, x22, x21
    add x1, x1, #1
    mov x2, #ESC_TEXT
    bl append_escaped
    add x21, x22, #1
    b inline_loop

inline_malformed_no_rb:
    add x0, x19, x21
    sub x1, x20, x21
    mov x2, #ESC_TEXT
    bl append_escaped
    mov x21, x20
    b inline_loop

inline_default:
    add x0, x19, x21
    mov x1, #1
    mov x2, #ESC_TEXT
    bl append_escaped
    add x21, x21, #1
    b inline_loop

inline_done:
    ldp x27, x28, [sp], #16
    ldp x25, x26, [sp], #16
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

append_escaped:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!

    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, #0

escaped_loop:
    cmp x22, x20
    b.hs escaped_done
    ldrb w23, [x19, x22]

    cmp w23, #60
    b.eq escaped_lt
    cmp w23, #38
    b.eq escaped_amp
    cmp x21, #ESC_HREF
    b.eq escaped_check_quote
    cmp w23, #62
    b.eq escaped_gt
escaped_check_quote:
    cmp x21, #ESC_CODE
    b.eq escaped_check_apos
    cmp w23, #34
    b.eq escaped_quot
escaped_check_apos:
    cmp x21, #ESC_TEXT
    b.ne escaped_raw
    cmp w23, #39
    b.eq escaped_apos
    b escaped_raw

escaped_lt:
    adrp x0, str_esc_lt@PAGE
    add x0, x0, str_esc_lt@PAGEOFF
    bl append_cstr
    b escaped_advance
escaped_amp:
    adrp x0, str_esc_amp@PAGE
    add x0, x0, str_esc_amp@PAGEOFF
    bl append_cstr
    b escaped_advance
escaped_gt:
    adrp x0, str_esc_gt@PAGE
    add x0, x0, str_esc_gt@PAGEOFF
    bl append_cstr
    b escaped_advance
escaped_quot:
    adrp x0, str_esc_quot@PAGE
    add x0, x0, str_esc_quot@PAGEOFF
    bl append_cstr
    b escaped_advance
escaped_apos:
    adrp x0, str_esc_apos@PAGE
    add x0, x0, str_esc_apos@PAGEOFF
    bl append_cstr
    b escaped_advance
escaped_raw:
    mov x0, x23
    bl append_char

escaped_advance:
    add x22, x22, #1
    b escaped_loop

escaped_done:
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

append_cstr:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!

    mov x19, x0
    bl _strlen
    mov x20, x0
    mov x0, x19
    mov x1, x20
    bl append_bytes

    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

append_bytes:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!

    mov x19, x0
    mov x20, x1
    cbz x20, append_bytes_done

    adrp x21, g_out_len@PAGE
    add x21, x21, g_out_len@PAGEOFF
    ldr x22, [x21]
    adrp x9, g_out_buf@PAGE
    ldr x0, [x9, g_out_buf@PAGEOFF]
    add x0, x0, x22
    mov x1, x19
    mov x2, x20
    bl _memcpy
    add x22, x22, x20
    str x22, [x21]

append_bytes_done:
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

append_char:
    adrp x9, g_out_buf@PAGE
    ldr x10, [x9, g_out_buf@PAGEOFF]
    adrp x11, g_out_len@PAGE
    add x11, x11, g_out_len@PAGEOFF
    ldr x12, [x11]
    strb w0, [x10, x12]
    add x12, x12, #1
    str x12, [x11]
    ret

is_fence:
    cmp x1, #3
    b.ne is_fence_no
    ldrb w2, [x0]
    cmp w2, #96
    b.ne is_fence_no
    ldrb w2, [x0, #1]
    cmp w2, #96
    b.ne is_fence_no
    ldrb w2, [x0, #2]
    cmp w2, #96
    b.ne is_fence_no
    mov x0, #1
    ret
is_fence_no:
    mov x0, #0
    ret

header_level:
    mov x2, #0
header_level_loop:
    cmp x2, x1
    b.hs header_level_no
    ldrb w3, [x0, x2]
    cmp w3, #35
    b.ne header_level_non_hash
    add x2, x2, #1
    b header_level_loop
header_level_non_hash:
    cbz x2, header_level_no
    cmp x2, #6
    b.hi header_level_no
    cmp w3, #32
    b.ne header_level_no
    mov x0, x2
    ret
header_level_no:
    mov x0, #0
    ret

find_char:
    mov x4, x2
find_char_loop:
    cmp x4, x1
    b.hs find_char_not_found
    ldrb w5, [x0, x4]
    cmp w5, w3
    b.eq find_char_found
    add x4, x4, #1
    b find_char_loop
find_char_found:
    mov x0, x4
    ret
find_char_not_found:
    mov x0, #-1
    ret

find_double_star:
    mov x3, x2
find_double_loop:
    add x4, x3, #1
    cmp x4, x1
    b.hs find_double_not_found
    ldrb w5, [x0, x3]
    cmp w5, #42
    b.ne find_double_next
    ldrb w5, [x0, x4]
    cmp w5, #42
    b.eq find_double_found
find_double_next:
    add x3, x3, #1
    b find_double_loop
find_double_found:
    mov x0, x3
    ret
find_double_not_found:
    mov x0, #-1
    ret

link_end:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!

    mov x19, x0
    mov x20, x1
    mov x21, x2

    mov x0, x19
    mov x1, x20
    add x2, x21, #1
    mov x3, #93
    bl find_char
    mov x22, x0
    cmp x22, #0
    b.lt link_end_fail

    add x9, x22, #1
    cmp x9, x20
    b.hs link_end_fail
    ldrb w10, [x19, x9]
    cmp w10, #40
    b.ne link_end_fail

    mov x0, x19
    mov x1, x20
    add x2, x22, #2
    mov x3, #41
    bl find_char
    cmp x0, #0
    b.lt link_end_fail
    add x0, x0, #1
    b link_end_done

link_end_fail:
    mov x0, #-1

link_end_done:
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

.section __DATA,__data
.p2align 3
g_in_buf:       .quad 0
g_out_buf:      .quad 0
g_para_buf:     .quad 0
g_in_len:       .quad 0
g_out_len:      .quad 0
g_para_len:     .quad 0
g_block_count:  .quad 0
g_in_para:      .quad 0
g_in_list:      .quad 0
g_in_code:      .quad 0

.section __TEXT,__cstring,cstring_literals
str_p_open:         .asciz "<p>"
str_p_close:        .asciz "</p>"
str_pre_open:       .asciz "<pre><code>"
str_pre_close:      .asciz "</code></pre>"
str_ul_open:        .asciz "<ul>"
str_ul_close:       .asciz "\n</ul>"
str_li_open:        .asciz "\n<li>"
str_li_close:       .asciz "</li>"
str_h_open:         .asciz "<h"
str_h_close:        .asciz "</h"
str_gt:             .asciz ">"
str_code_open:      .asciz "<code>"
str_code_close:     .asciz "</code>"
str_strong_open:    .asciz "<strong>"
str_strong_close:   .asciz "</strong>"
str_a_open:         .asciz "<a href=\""
str_a_mid:          .asciz "\">"
str_a_close:        .asciz "</a>"
str_esc_lt:         .asciz "&lt;"
str_esc_gt:         .asciz "&gt;"
str_esc_amp:        .asciz "&amp;"
str_esc_quot:       .asciz "&quot;"
str_esc_apos:       .asciz "&#39;"

path_hello_in:      .asciz "examples/markdown/fixtures/hello.md"
path_hello_out:     .asciz "examples/markdown/fixtures/hello.actual.html"
path_full_in:       .asciz "examples/markdown/fixtures/full.md"
path_full_out:      .asciz "examples/markdown/fixtures/full.actual.html"
path_edge_in:       .asciz "examples/markdown/fixtures/edge.md"
path_edge_out:      .asciz "examples/markdown/fixtures/edge.actual.html"

path_hello_in_alt:  .asciz "../markdown/fixtures/hello.md"
path_hello_out_alt: .asciz "../markdown/fixtures/hello.actual.html"
path_full_in_alt:   .asciz "../markdown/fixtures/full.md"
path_full_out_alt:  .asciz "../markdown/fixtures/full.actual.html"
path_edge_in_alt:   .asciz "../markdown/fixtures/edge.md"
path_edge_out_alt:  .asciz "../markdown/fixtures/edge.actual.html"
