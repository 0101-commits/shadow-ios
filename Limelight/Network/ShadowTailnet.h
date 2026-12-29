//
//  ShadowTailnet.h
//  Shadow
//
//  Decides where the pairing PIN may go: only to an address in the Tailscale
//  range whose packets leave through a VPN connection that has an address in
//  that range as well. (Another VPN app that uses the same range would count too.)
//
//  Plain C without app dependencies, so Tests/shadow_tailnet_test.c can check it.
//

#ifndef ShadowTailnet_h
#define ShadowTailnet_h

#include <arpa/inet.h>
#include <ifaddrs.h>
#include <net/if.h>
#include <netdb.h>
#include <netinet/in.h>
#include <stdbool.h>
#include <string.h>
#include <strings.h>
#include <sys/socket.h>
#include <unistd.h>

// Name of the interfaces iOS gives to VPN apps
#define SHADOW_TUNNEL_PREFIX "utun"

// Tailscale hands out 100.64.0.0/10 and fd7a:115c:a1e0::/48.
static inline bool ShadowIsTailnetAddress(const struct sockaddr* address) {
    if (address == NULL) {
        return false;
    }
    if (address->sa_family == AF_INET) {
        uint32_t v4 = ntohl(((const struct sockaddr_in*)address)->sin_addr.s_addr);
        return (v4 & 0xFFC00000) == 0x64400000;
    }
    if (address->sa_family == AF_INET6) {
        static const uint8_t prefix[6] = { 0xfd, 0x7a, 0x11, 0x5c, 0xa1, 0xe0 };
        return memcmp(((const struct sockaddr_in6*)address)->sin6_addr.s6_addr, prefix, sizeof(prefix)) == 0;
    }
    return false;
}

static inline bool ShadowSameAddress(const struct sockaddr* a, const struct sockaddr* b) {
    if (a == NULL || b == NULL || a->sa_family != b->sa_family) {
        return false;
    }
    if (a->sa_family == AF_INET) {
        return ((const struct sockaddr_in*)a)->sin_addr.s_addr == ((const struct sockaddr_in*)b)->sin_addr.s_addr;
    }
    if (a->sa_family == AF_INET6) {
        return memcmp(&((const struct sockaddr_in6*)a)->sin6_addr, &((const struct sockaddr_in6*)b)->sin6_addr, sizeof(struct in6_addr)) == 0;
    }
    return false;
}

// Asks the system which of our own addresses it would use to reach the given one
// (no packet is sent) and accepts only a Tailscale address on a tunnel interface.
// The range alone is not enough: mobile carriers and some public Wi-Fi networks
// use 100.64.0.0/10 as well.
static inline bool ShadowLeavesThroughTunnel(const struct sockaddr* address, socklen_t length, const char* tunnelPrefix) {
    struct sockaddr_storage target, own;
    socklen_t ownLength = sizeof(own);
    if (address == NULL || length > sizeof(target)) {
        return false;
    }
    memset(&target, 0, sizeof(target));
    memcpy(&target, address, length);
    if (target.ss_family == AF_INET) {
        ((struct sockaddr_in*)&target)->sin_port = htons(47880);
    }
    else if (target.ss_family == AF_INET6) {
        ((struct sockaddr_in6*)&target)->sin6_port = htons(47880);
    }
    else {
        return false;
    }

    int fd = socket(target.ss_family, SOCK_DGRAM, 0);
    if (fd < 0) {
        return false;
    }
    bool routed = connect(fd, (struct sockaddr*)&target, length) == 0 &&
                  getsockname(fd, (struct sockaddr*)&own, &ownLength) == 0;
    close(fd);
    if (!routed || !ShadowIsTailnetAddress((struct sockaddr*)&own)) {
        return false;
    }

    struct ifaddrs* list = NULL;
    if (getifaddrs(&list) != 0) {
        return false;
    }
    bool tunnel = false;
    for (struct ifaddrs* ifa = list; ifa != NULL && !tunnel; ifa = ifa->ifa_next) {
        tunnel = (ifa->ifa_flags & IFF_UP) != 0 &&
                 strncmp(ifa->ifa_name, tunnelPrefix, strlen(tunnelPrefix)) == 0 &&
                 ShadowSameAddress(ifa->ifa_addr, (struct sockaddr*)&own);
    }
    freeifaddrs(list);
    return tunnel;
}

// Looks the name up and writes the numeric address to use for it. Fails unless
// every answer is a Tailscale address and the chosen one is reached through the
// tunnel. Blocking (name lookup).
static inline bool ShadowTailnetAddressOfName(const char* name, const char* tunnelPrefix, char* out, size_t outLength) {
    if (name == NULL || name[0] == '\0' || out == NULL || outLength == 0) {
        return false;
    }
    struct addrinfo hints;
    memset(&hints, 0, sizeof(hints));
    hints.ai_family = AF_UNSPEC;
    hints.ai_socktype = SOCK_STREAM;
    // A plain number stays as it is. On an IPv6-only mobile network (NAT64) the lookup
    // could add a translated address to it, and that one is outside the Tailscale range.
    struct in_addr number;
    if (inet_pton(AF_INET, name, &number) == 1) {
        hints.ai_flags = AI_NUMERICHOST;
    }
    struct addrinfo* list = NULL;
    if (getaddrinfo(name, NULL, &hints, &list) != 0 || list == NULL) {
        return false;
    }

    // The helper listens on the IPv4 address of the PC, so prefer that one
    struct addrinfo* chosen = NULL;
    bool allInside = true;
    for (struct addrinfo* ai = list; ai != NULL; ai = ai->ai_next) {
        if (!ShadowIsTailnetAddress(ai->ai_addr)) {
            allInside = false;
            break;
        }
        if (chosen == NULL || (chosen->ai_family != AF_INET && ai->ai_family == AF_INET)) {
            chosen = ai;
        }
    }
    bool ok = allInside && chosen != NULL &&
              ShadowLeavesThroughTunnel(chosen->ai_addr, chosen->ai_addrlen, tunnelPrefix) &&
              getnameinfo(chosen->ai_addr, chosen->ai_addrlen, out, (socklen_t)outLength, NULL, 0, NI_NUMERICHOST) == 0;
    freeaddrinfo(list);
    return ok;
}

// Writes the numeric address the pairing PIN may be sent to. The PIN proves which PC is the
// right one, so the name the user typed and the address the pairing request goes to must
// stand for the same PC. Blocking (name lookup).
static inline bool ShadowPairingTarget(const char* typedName, const char* pairingAddress, char* out, size_t outLength) {
    char pairing[NI_MAXHOST];
    return ShadowTailnetAddressOfName(typedName, SHADOW_TUNNEL_PREFIX, out, outLength) &&
           ShadowTailnetAddressOfName(pairingAddress, SHADOW_TUNNEL_PREFIX, pairing, sizeof(pairing)) &&
           strcmp(out, pairing) == 0;
}

// A full MagicDNS name of the PC with this short name ("pc" -> "pc.<tailnet>.ts.net").
// Only shadow-stage2 uses this today (on master only the test does): there, a name the
// helper reports becomes the address of the PC only when it passes this check.
static inline bool ShadowIsFullNameOf(const char* fullName, const char* shortName) {
    static const char suffix[] = ".ts.net";
    if (fullName == NULL || shortName == NULL || shortName[0] == '\0') {
        return false;
    }
    size_t full = strlen(fullName), brief = strlen(shortName), end = sizeof(suffix) - 1;
    if (full <= brief + end || strncasecmp(fullName, shortName, brief) != 0 || fullName[brief] != '.' ||
        strcasecmp(fullName + full - end, suffix) != 0) {
        return false;
    }
    for (const char* c = fullName; *c != '\0'; c++) {
        bool letter = (*c >= 'a' && *c <= 'z') || (*c >= 'A' && *c <= 'Z') || (*c >= '0' && *c <= '9');
        if (!letter && *c != '-' && *c != '.') {
            return false;
        }
    }
    return true;
}

#endif
