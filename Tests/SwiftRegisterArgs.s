.text

// getpid takes no arguments. Populate the call registers directly so Swift
// cannot discard the scalar inputs or put the objects in different registers.
.macro scalar_args
    mov x0, #0
    mov x1, #7
    mov x2, #0x8000000000000000
    mov x3, #-1
    mov x4, #8
    mov x5, #-8
    mov x6, #0
    mov x7, #1
.endmacro

// Swift.String.count takes the string in x0/x1. The direct Swift guard
// must preserve the same registered-object scan as the general bridge,
// even when objects appear only in x3 and x20.
.globl _scan_swift_word
_scan_swift_word:
    stp x20, x30, [sp, #-16]!
    mov x20, x4
    mov x4, #0
    mov x5, #0
    mov x6, #0
    mov x7, #0
    bl "_$sSS5countSivg"
    ldp x20, x30, [sp], #16
    ret

.globl _scan_mixed_args
_scan_mixed_args:
    stp x20, x30, [sp, #-16]!
    mov x9, x0
    mov x10, x1
    mov x20, x2
    scalar_args
    mov x1, x9
    mov x7, x10
    bl _getpid
    ldp x20, x30, [sp], #16
    ret

// Leave just one object register populated so each SIMD lane is checked
// before any successful candidate can switch the scan to scalar preparation.
.macro object_if_selected reg, index
    cmp x10, #\index
    csel \reg, x9, \reg, eq
.endmacro

.globl _scan_one_arg
_scan_one_arg:
    stp x20, x30, [sp, #-16]!
    mov x9, x0
    mov x10, x1
    scalar_args
    mov x20, #0
    object_if_selected x0, 0
    object_if_selected x1, 1
    object_if_selected x2, 2
    object_if_selected x3, 3
    object_if_selected x4, 4
    object_if_selected x5, 5
    object_if_selected x6, 6
    object_if_selected x7, 7
    object_if_selected x20, 20
    bl _getpid
    ldp x20, x30, [sp], #16
    ret
