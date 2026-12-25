// Checks the rules that decide where the pairing PIN may go (ShadowTailnet.h).
//   cc -Wall -Wextra -Werror -o /tmp/shadow_tailnet_test Tests/shadow_tailnet_test.c && /tmp/shadow_tailnet_test
// With two arguments (name, interface prefix) it prints the address the app would use, or "refused".

#include <stdio.h>
#include <stdlib.h>
#include "../Limelight/Network/ShadowTailnet.h"

static int failures;

static void check(bool ok, const char* what) {
    if (!ok) {
        failures++;
        fprintf(stderr, "FAIL %s\n", what);
    }
}

static socklen_t parse(const char* text, struct sockaddr_storage* out) {
    memset(out, 0, sizeof(*out));
    struct sockaddr_in* v4 = (struct sockaddr_in*)out;
    struct sockaddr_in6* v6 = (struct sockaddr_in6*)out;
    if (inet_pton(AF_INET, text, &v4->sin_addr) == 1) {
        v4->sin_family = AF_INET;
        return sizeof(*v4);
    }
    if (inet_pton(AF_INET6, text, &v6->sin6_addr) == 1) {
        v6->sin6_family = AF_INET6;
        return sizeof(*v6);
    }
    fprintf(stderr, "bad test address %s\n", text);
    exit(2);
}

static bool inRange(const char* text) {
    struct sockaddr_storage address;
    parse(text, &address);
    return ShadowIsTailnetAddress((struct sockaddr*)&address);
}

static bool leaves(const char* text, const char* prefix) {
    struct sockaddr_storage address;
    socklen_t length = parse(text, &address);
    return ShadowLeavesThroughTunnel((struct sockaddr*)&address, length, prefix);
}

int main(int argc, char** argv) {
    char out[NI_MAXHOST];
    if (argc == 3) {
        puts(ShadowTailnetAddressOfName(argv[1], argv[2], out, sizeof(out)) ? out : "refused");
        return 0;
    }

    static const char* const inside[] = { "100.64.0.0", "100.64.0.1", "100.97.12.34", "100.127.255.255", "fd7a:115c:a1e0::1", "fd7a:115c:a1e0:ab12::7" };
    static const char* const outside[] = { "192.168.0.5", "10.0.0.2", "172.16.0.9", "127.0.0.1", "169.254.1.1", "100.63.255.255", "100.128.0.1", "8.8.8.8",
                                           "::1", "fe80::1", "fd00::1", "fd7a:115c:a1e1::1", "::ffff:100.64.0.1", "2001:db8::1" };
    for (size_t i = 0; i < sizeof(inside) / sizeof(inside[0]); i++) {
        check(inRange(inside[i]), inside[i]);
    }
    for (size_t i = 0; i < sizeof(outside) / sizeof(outside[0]); i++) {
        check(!inRange(outside[i]), outside[i]);
    }
    check(!ShadowIsTailnetAddress(NULL), "no address");

    // An address in the range is not enough: it must leave through a tunnel interface
    check(!leaves("127.0.0.1", "lo"), "loopback is no tunnel to the tailnet");
    check(!leaves("100.64.0.1", "no-such-interface"), "range without a tunnel");
    check(!ShadowTailnetAddressOfName("127.0.0.1", "lo", out, sizeof(out)), "name of a local address");
    check(!ShadowTailnetAddressOfName("192.168.0.5", "utun", out, sizeof(out)), "address on the home network");
    check(!ShadowTailnetAddressOfName("100.64.0.1", "no-such-interface", out, sizeof(out)), "range address without a tunnel");
    check(!ShadowTailnetAddressOfName("", "utun", out, sizeof(out)), "empty name");
    check(!ShadowTailnetAddressOfName(NULL, "utun", out, sizeof(out)), "no name");

    check(ShadowIsFullNameOf("pc.tail1a2b.ts.net", "pc"), "full name");
    check(ShadowIsFullNameOf("PC.tail1a2b.TS.NET", "pc"), "full name in capitals");
    check(ShadowIsFullNameOf("my-pc.tail-scale.ts.net", "my-pc"), "full name with dashes");
    check(!ShadowIsFullNameOf("pc.example.com", "pc"), "outside domain");
    check(!ShadowIsFullNameOf("pc.ts.net.example.com", "pc"), "suffix in the middle");
    check(!ShadowIsFullNameOf("pc.evil-ts.net", "pc"), "look-alike suffix");
    check(!ShadowIsFullNameOf("pc.ts.net", "pc"), "name without a tailnet");
    check(!ShadowIsFullNameOf("pc2.tail1a2b.ts.net", "pc"), "other PC");
    check(!ShadowIsFullNameOf("pc.a/b.ts.net", "pc"), "name with other characters");
    check(!ShadowIsFullNameOf("pc.a@b.ts.net", "pc"), "name with an at sign");
    check(!ShadowIsFullNameOf(NULL, "pc"), "no full name");
    check(!ShadowIsFullNameOf("pc.tail1a2b.ts.net", ""), "no short name");

    if (failures == 0) {
        puts("shadow_tailnet_test: all checks passed");
    }
    return failures == 0 ? 0 : 1;
}
