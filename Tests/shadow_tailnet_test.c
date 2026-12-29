// Checks the rules that decide where the pairing PIN may go (ShadowTailnet.h).
//   cc -Wall -Wextra -Werror -o /tmp/shadow_tailnet_test Tests/shadow_tailnet_test.c && /tmp/shadow_tailnet_test
// With two arguments (name, interface prefix) it prints the address the app would use, or "refused".

#include <arpa/inet.h>
#include <ifaddrs.h>
#include <net/if.h>
#include <netdb.h>
#include <netinet/in.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <sys/socket.h>
#include <unistd.h>

static int failures;

static void check(bool ok, const char* what) {
    if (!ok) {
        failures++;
        fprintf(stderr, "FAIL %s\n", what);
    }
}

// A made-up network: what the name "pc" leads to, our own address on the way there and our interfaces.
// While `net` is set, the system calls below answer from it. Otherwise they ask the real system.
struct network {
    const char* pc[3];
    const char* own;
    struct { const char* name; const char* address; bool down; } interfaces[3];
    const char* translated; // what an IPv6-only mobile network (NAT64) adds to a plain number
};
static const struct network* net;
static char asked[NI_MAXHOST]; // the address we last asked the way to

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

static int fakeLookup(const char* name, const char* service, const struct addrinfo* hints, struct addrinfo** list) {
    static struct addrinfo answers[3];
    static struct sockaddr_storage addresses[3];
    if (net == NULL) {
        return getaddrinfo(name, service, hints, list);
    }
    const char* numeric[3] = { name, NULL, NULL };
    const char* const* texts = strcmp(name, "pc") == 0 ? net->pc : numeric;
    if (hints->ai_flags & AI_NUMERICHOST) {
        if (texts == net->pc) {
            return EAI_NONAME;
        }
    }
    else if (net->translated != NULL) {
        // Apple's lookup puts the translated address in front, unless it is told that the name is a number
        numeric[0] = net->translated;
        numeric[1] = name;
    }
    memset(answers, 0, sizeof(answers));
    for (int i = 0; i < 3 && texts[i] != NULL; i++) {
        answers[i].ai_addrlen = parse(texts[i], &addresses[i]);
        answers[i].ai_addr = (struct sockaddr*)&addresses[i];
        answers[i].ai_family = addresses[i].ss_family;
        if (i > 0) {
            answers[i - 1].ai_next = &answers[i];
        }
    }
    *list = answers;
    return texts[0] != NULL ? 0 : EAI_NONAME;
}

static void fakeLookupDone(struct addrinfo* list) {
    if (net == NULL) {
        freeaddrinfo(list);
    }
}

static int fakeSocket(int family, int type, int protocol) {
    return net == NULL ? socket(family, type, protocol) : 0;
}

static int fakeConnect(int fd, const struct sockaddr* address, socklen_t length) {
    char port[NI_MAXSERV] = "0";
    if (net == NULL) {
        return connect(fd, address, length);
    }
    getnameinfo(address, length, asked, sizeof(asked), port, sizeof(port), NI_NUMERICHOST | NI_NUMERICSERV);
    return net->own != NULL && strcmp(port, "0") != 0 ? 0 : -1; // Apple's connect refuses port 0
}

static int fakeOwnAddress(int fd, struct sockaddr* address, socklen_t* length) {
    if (net == NULL) {
        return getsockname(fd, address, length);
    }
    struct sockaddr_storage own;
    *length = parse(net->own, &own);
    memcpy(address, &own, *length);
    return 0;
}

static int fakeClose(int fd) {
    return net == NULL ? close(fd) : 0;
}

static int fakeInterfaces(struct ifaddrs** list) {
    static struct ifaddrs entries[3];
    static struct sockaddr_storage addresses[3];
    if (net == NULL) {
        return getifaddrs(list);
    }
    memset(entries, 0, sizeof(entries));
    for (int i = 0; i < 3 && net->interfaces[i].name != NULL; i++) {
        entries[i].ifa_name = (char*)net->interfaces[i].name;
        if (net->interfaces[i].address != NULL) {
            parse(net->interfaces[i].address, &addresses[i]);
            entries[i].ifa_addr = (struct sockaddr*)&addresses[i];
        }
        entries[i].ifa_flags = net->interfaces[i].down ? 0 : IFF_UP;
        if (i > 0) {
            entries[i - 1].ifa_next = &entries[i];
        }
    }
    *list = entries;
    return 0;
}

static void fakeInterfacesDone(struct ifaddrs* list) {
    if (net == NULL) {
        freeifaddrs(list);
    }
}

#define getaddrinfo fakeLookup
#define freeaddrinfo fakeLookupDone
#define socket fakeSocket
#define connect fakeConnect
#define getsockname fakeOwnAddress
#define close fakeClose
#define getifaddrs fakeInterfaces
#define freeifaddrs fakeInterfacesDone
#include "../Limelight/Network/ShadowTailnet.h"
#undef getaddrinfo
#undef freeaddrinfo
#undef socket
#undef connect
#undef getsockname
#undef close
#undef getifaddrs
#undef freeifaddrs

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

// The address the PIN would go to when the user typed "pc" and the pairing request goes to `pairing`
static const char* target(struct network network, const char* pairing) {
    static char out[NI_MAXHOST];
    net = &network;
    asked[0] = '\0';
    bool ok = ShadowPairingTarget("pc", pairing, out, sizeof(out));
    net = NULL;
    return ok ? out : "refused";
}

static void expect(const char* wanted, const char* got, const char* what) {
    if (strcmp(wanted, got) != 0) {
        fprintf(stderr, "wanted %s, got %s: ", wanted, got);
        check(false, what);
    }
    else if (strcmp(wanted, "refused") != 0 && strcmp(wanted, asked) != 0) {
        // The tunnel only counts when it is the way to the address the PIN goes to
        fprintf(stderr, "wanted the way to %s, asked for the way to %s: ", wanted, asked);
        check(false, what);
    }
}

static void checkMadeUpNetworks(void) {
    struct network home = { .pc = { "100.97.12.34" }, .own = "100.101.1.1",
                            .interfaces = { { "lo0", "127.0.0.1", false }, { "en0", "192.168.0.7", false }, { "utun7", "100.101.1.1", false } } };
    expect("100.97.12.34", target(home, "pc"), "Tailscale on, pairing by name");
    expect("100.97.12.34", target(home, "100.97.12.34"), "Tailscale on, pairing by address");

    // The PIN proves which PC is the right one, so both requests have to go to the same one
    expect("refused", target(home, "192.168.0.5"), "pairing goes to the home network");
    expect("refused", target(home, "100.97.12.99"), "pairing goes to another PC in the tailnet");
    expect("refused", target(home, ""), "pairing address is not known");
    expect("refused", target(home, NULL), "no pairing address");

    // Some public Wi-Fi networks and mobile carriers use 100.64.0.0/10 as well
    struct network wifi = { .pc = { "100.97.12.34" }, .own = "100.70.0.2", .interfaces = { { "en0", "100.70.0.2", false } } };
    expect("refused", target(wifi, "pc"), "public Wi-Fi in the same range");
    struct network carrier = { .pc = { "100.97.12.34" }, .own = "100.70.0.2", .interfaces = { { "pdp_ip0", "100.70.0.2", false } } };
    expect("refused", target(carrier, "pc"), "mobile carrier in the same range");
    struct network aside = { .pc = { "100.97.12.34" }, .own = "100.70.0.2",
                             .interfaces = { { "utun7", "100.101.1.1", false }, { "en0", "100.70.0.2", false } } };
    expect("refused", target(aside, "pc"), "a tunnel exists, but the way to the PC is the Wi-Fi");
    struct network bare = aside;
    bare.interfaces[0].address = NULL;
    expect("refused", target(bare, "pc"), "the tunnel has no address, the way to the PC is the Wi-Fi");

    struct network off = home;
    off.interfaces[2].down = true;
    expect("refused", target(off, "pc"), "tunnel is down");
    struct network unreachable = home;
    unreachable.own = NULL;
    expect("refused", target(unreachable, "pc"), "no way to the PC");
    struct network otherVpn = { .pc = { "100.97.12.34" }, .own = "10.8.0.2", .interfaces = { { "utun5", "10.8.0.2", false } } };
    expect("refused", target(otherVpn, "pc"), "VPN outside the range");

    struct network mixed = home;
    mixed.pc[1] = "192.168.0.5";
    expect("refused", target(mixed, "pc"), "second answer is outside the tailnet");
    mixed.pc[0] = "192.168.0.5";
    mixed.pc[1] = "100.97.12.34";
    expect("refused", target(mixed, "pc"), "first answer is outside the tailnet");
    struct network outsider = home;
    outsider.pc[0] = "192.168.0.5";
    expect("refused", target(outsider, "pc"), "name leads to the home network");
    struct network unknown = home;
    unknown.pc[0] = NULL;
    expect("refused", target(unknown, "pc"), "name is not known");

    struct network both = home;
    both.pc[0] = "fd7a:115c:a1e0::5";
    both.pc[1] = "100.97.12.34";
    expect("100.97.12.34", target(both, "pc"), "the helper listens on IPv4, which comes last");
    both.pc[0] = "100.97.12.34";
    both.pc[1] = "fd7a:115c:a1e0::5";
    expect("100.97.12.34", target(both, "pc"), "the helper listens on IPv4, which comes first");
    struct network six = { .pc = { "fd7a:115c:a1e0::5" }, .own = "fd7a:115c:a1e0::9", .interfaces = { { "utun7", "fd7a:115c:a1e0::9", false } } };
    expect("fd7a:115c:a1e0::5", target(six, "pc"), "IPv6 only");
    six.interfaces[0].name = "en0";
    expect("refused", target(six, "pc"), "IPv6 without a tunnel");
    struct network sixAside = { .pc = { "fd7a:115c:a1e0::5" }, .own = "fd7a:115c:a1e0::70",
                                .interfaces = { { "utun7", "fd7a:115c:a1e0::9", false }, { "en0", "fd7a:115c:a1e0::70", false } } };
    expect("refused", target(sixAside, "pc"), "a tunnel exists, but the IPv6 way to the PC is the Wi-Fi");

    struct network nat64 = { .pc = { "100.97.12.34" }, .own = "100.101.1.1", .translated = "2001:db8:64::6461:c22",
                             .interfaces = { { "utun7", "100.101.1.1", false }, { "pdp_ip0", "2001:db8::7", false } } };
    expect("100.97.12.34", target(nat64, "100.97.12.34"), "IPv6-only mobile network (NAT64), pairing by address");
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
    struct sockaddr other = { .sa_family = AF_UNIX };
    check(!ShadowIsTailnetAddress(&other), "other kind of address");

    // An address in the range is not enough: it must leave through a tunnel interface
    check(!leaves("127.0.0.1", "lo"), "loopback is no tunnel to the tailnet");
    check(!leaves("100.64.0.1", "no-such-interface"), "range without a tunnel");
    check(!ShadowTailnetAddressOfName("127.0.0.1", "lo", out, sizeof(out)), "name of a local address");
    check(!ShadowTailnetAddressOfName("192.168.0.5", "utun", out, sizeof(out)), "address on the home network");
    check(!ShadowTailnetAddressOfName("100.64.0.1", "no-such-interface", out, sizeof(out)), "range address without a tunnel");
    check(!ShadowTailnetAddressOfName("", "utun", out, sizeof(out)), "empty name");
    check(!ShadowTailnetAddressOfName(NULL, "utun", out, sizeof(out)), "no name");
    checkMadeUpNetworks();

    check(ShadowIsFullNameOf("pc.tail1a2b.ts.net", "pc"), "full name");
    check(ShadowIsFullNameOf("PC.tail1a2b.TS.NET", "pc"), "full name in capitals");
    check(ShadowIsFullNameOf("my-pc.tail-scale.ts.net", "my-pc"), "full name with dashes");
    check(!ShadowIsFullNameOf("pc.example.com", "pc"), "outside domain");
    check(!ShadowIsFullNameOf("pc.ts.net.example.com", "pc"), "suffix in the middle");
    check(!ShadowIsFullNameOf("pc.evil-ts.net", "pc"), "look-alike suffix");
    check(!ShadowIsFullNameOf("pc.ts.net", "pc"), "name without a tailnet");
    check(!ShadowIsFullNameOf("pc2.tail1a2b.ts.net", "pc"), "other PC");
    check(!ShadowIsFullNameOf("tv.tail1a2b.ts.net", "pc"), "other PC, name of the same length");
    check(!ShadowIsFullNameOf("pc.a/b.ts.net", "pc"), "name with other characters");
    check(!ShadowIsFullNameOf("pc.a@b.ts.net", "pc"), "name with an at sign");
    check(!ShadowIsFullNameOf(NULL, "pc"), "no full name");
    check(!ShadowIsFullNameOf("pc.tail1a2b.ts.net", ""), "no short name");
    check(!ShadowIsFullNameOf(".tail1a2b.ts.net", ""), "no short name, full name starts with a dot");
    check(!ShadowIsFullNameOf("pc.tail1a2b.ts.net", NULL), "short name is not known");

    if (failures == 0) {
        puts("shadow_tailnet_test: all checks passed");
    }
    return failures == 0 ? 0 : 1;
}
