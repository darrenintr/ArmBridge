#include <stdio.h>
#include <stdlib.h>

int main(int argc, char **argv) {
    char input[64];
    const char *value = getenv("ARMBRIDGE_CLI_TEST");
    if (argc != 3 || !value || !fgets(input, sizeof input, stdin)) return 70;
#if defined(__arm64__)
    if (getenv("HAO_FLAGS") || getenv("HAO_ARM_CLI_FD") || getenv("HAO_TEST_ONLY") ||
        getenv("HAO_ROUTED_PATH") || getenv("HAO_ROUTED_ARGV0")) return 71;
    puts("arm64");
#else
    puts("x86_64");
#endif
    printf("%s\n%s\n%s\n%s\n%s", argv[0], argv[1], argv[2], value, input);
    fputs("fixture stderr\n", stderr);
    return 23;
}
