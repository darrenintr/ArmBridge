.text

// The 2048-entry primary cache indexes the low 13 address bits.
.p2align 13
.globl _guest_primary_low
_guest_primary_low:
    add x0, x0, #1
    ret

.p2align 12
.globl _guest_primary_high
_guest_primary_high:
    add x0, x0, #1
    ret

// Both tables use the same primary slots. The 64 consecutive branch PCs
// in the first table represent every victim hash for its loaded address.
.p2align 13
.space 512
.globl _guest_evict_first
_guest_evict_first:
.rept 64
    b Lfirst
.endr
Lfirst:
    add x0, x0, #2
    ret

.p2align 13
.space 512
.globl _guest_evict_second
_guest_evict_second:
.rept 64
    b Lsecond
.endr
Lsecond:
    add x0, x0, #3
    ret
