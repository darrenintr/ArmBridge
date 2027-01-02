#include "native_gpu.h"
#include <assert.h>
#include <stdio.h>

#define CONTENTS HAO_GPU_ROOT "Example.bundle/Contents/"
#define DRIVER CONTENTS "MacOS/Example"
#define PRIVATE CONTENTS "Resources/libBackend.dylib"
#define NESTED CONTENTS "Resources/Codec.bundle/Contents/MacOS/Codec"

int main(int argc, char **argv)
{
    assert(argc == 2);
    assert(hao_gpu_request(DRIVER, HAO_COREFOUNDATION));
    assert(hao_gpu_request(PRIVATE, DRIVER));
    assert(hao_gpu_request(NESTED, DRIVER));
    assert(hao_gpu_request(PRIVATE, NESTED));
    assert(!hao_gpu_request(PRIVATE, HAO_COREFOUNDATION));
    assert(!hao_gpu_request(NESTED, HAO_COREFOUNDATION));
    assert(!hao_gpu_request(CONTENTS "MacOS/Other", HAO_COREFOUNDATION));
    assert(!hao_gpu_request(DRIVER, "/Applications/Example.app/Contents/MacOS/Example"));
    assert(!hao_gpu_request("/tmp" DRIVER, HAO_COREFOUNDATION));
    assert(!hao_gpu_request(HAO_GPU_ROOT "Subdir/Example.bundle/Contents/MacOS/Example", HAO_COREFOUNDATION));
    assert(!hao_gpu_request(PRIVATE, HAO_GPU_ROOT "Example2.bundle/Contents/MacOS/Example2"));
    assert(!hao_gpu_request(PRIVATE, HAO_GPU_ROOT "Example.bundle/Contents2/MacOS/Example"));
    assert(!hao_gpu_protected_path(argv[1]));
    assert(!hao_gpu_protected_path("/usr/bin/../bin/true"));
    assert(hao_gpu_protected_path("/usr/bin/true"));
    puts("PASS: native GPU driver, private dependencies, caller and path restrictions");
    return 0;
}
