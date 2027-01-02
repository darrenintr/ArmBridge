.text

// Keep one import call site per entry so repeated calls exercise the cached
// boundary. Swift cannot fold these retain/release pairs into guest ARC.
.macro arc_call name, target
    .globl \name
\name:
    str x30, [sp, #-16]!
    bl \target
    ldr x30, [sp], #16
    ret
.endmacro

arc_call _arc_retain, _swift_retain
arc_call _arc_release, _swift_release
arc_call _arc_bridge_retain, _swift_bridgeObjectRetain
arc_call _arc_bridge_release, _swift_bridgeObjectRelease
arc_call _array_copy, _swift_arrayInitWithCopy
arc_call _array_destroy, _swift_arrayDestroy
