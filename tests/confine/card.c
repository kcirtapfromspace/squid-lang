// Draws on the graphics card of a Mac, by way of Metal: a shader is compiled, which another process does, runs, and its result is read.
// 0 if the number is right, 1 if there is no card, 2 if the shader is not compiled, 3 if the number is wrong.
#include <objc/message.h>
#include <objc/runtime.h>
#include <stdint.h>

typedef struct { uint64_t w, h, d; } Size;
extern id MTLCreateSystemDefaultDevice(void);
static id ask(id to, const char *what) { return ((id (*)(id, SEL))objc_msgSend)(to, sel_registerName(what)); }
static id give(id to, const char *what, const void *x) { return ((id (*)(id, SEL, const void *))objc_msgSend)(to, sel_registerName(what), x); }
static id text(const char *x) { return give((id)objc_getClass("NSString"), "stringWithUTF8String:", x); }

int card(void) {
    id c = MTLCreateSystemDefaultDevice();
    if (!c) return 1;
    id all = ((id (*)(id, SEL, id, id, id *))objc_msgSend)(c, sel_registerName("newLibraryWithSource:options:error:"),
        text("kernel void f(device uint *out [[buffer(0)]]) { out[0] = 6 * 7; }"), 0, 0);
    if (!all) return 2;
    id line = ((id (*)(id, SEL, id, id *))objc_msgSend)(c, sel_registerName("newComputePipelineStateWithFunction:error:"), give(all, "newFunctionWithName:", text("f")), 0);
    if (!line) return 2;
    id room = ((id (*)(id, SEL, uint64_t, uint64_t))objc_msgSend)(c, sel_registerName("newBufferWithLength:options:"), 16, 0);
    id work = ask(ask(c, "newCommandQueue"), "commandBuffer"), e = ask(work, "computeCommandEncoder");
    give(e, "setComputePipelineState:", line);
    ((void (*)(id, SEL, id, uint64_t, uint64_t))objc_msgSend)(e, sel_registerName("setBuffer:offset:atIndex:"), room, 0, 0);
    ((void (*)(id, SEL, Size, Size))objc_msgSend)(e, sel_registerName("dispatchThreadgroups:threadsPerThreadgroup:"), (Size){1, 1, 1}, (Size){1, 1, 1});
    ask(e, "endEncoding");
    ask(work, "commit");
    ask(work, "waitUntilCompleted");
    return *(uint32_t *)ask(room, "contents") == 42 ? 0 : 3;
}
