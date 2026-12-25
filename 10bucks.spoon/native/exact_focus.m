// Window-ID-specific foreground activation. SkyLight sequence adapted from
// yabai b96339d1, src/window_manager.c; see LICENSE.yabai.txt (MIT).
#import <ApplicationServices/ApplicationServices.h>
#import <Carbon/Carbon.h>
#include <dlfcn.h>
#include <stdint.h>
#include <string.h>
#include "lua.h"
#include "lauxlib.h"

static int focus(lua_State *L) {
    AXUIElementRef window = *(AXUIElementRef *)luaL_checkudata(L, 1, "hs.axuielement");
    const lua_Integer requested = luaL_checkinteger(L, 2), owner = luaL_checkinteger(L, 3);
    bool ok = false;
    if (!window || requested <= 0 || requested > UINT32_MAX || owner <= 0 || owner > INT32_MAX) goto done;
    AXError (*windowID)(AXUIElementRef, CGWindowID *) = dlsym(RTLD_DEFAULT, "_AXUIElementGetWindow");
    pid_t pid; CGWindowID id;
    if (!windowID || AXUIElementGetPid(window, &pid) != kAXErrorSuccess || pid != owner ||
        windowID(window, &id) != kAXErrorSuccess || id != requested) goto done;
    ProcessSerialNumber psn;
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    if (GetProcessForPID(pid, &psn) != noErr) goto done;
#pragma clang diagnostic pop
    void *sky = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY | RTLD_LOCAL);
    if (!sky) goto done;
    CGError (*front)(ProcessSerialNumber *, uint32_t, uint32_t) = dlsym(sky, "_SLPSSetFrontProcessWithOptions");
    CGError (*post)(ProcessSerialNumber *, uint8_t *) = dlsym(sky, "SLPSPostEventRecordTo");
    uint8_t event[0xf8] = {0};
    event[0x04] = sizeof(event); event[0x3a] = 0x10;
    memcpy(event + 0x3c, &id, sizeof(id));
    for (size_t i = 0x14; i <= 0x2c; i += 8) memcpy(event + i, "\x80\x84\x2e\xc1", 4);
    event[0x08] = 1;
    if (front && post && front(&psn, id, 0x200) == 0 && post(&psn, event) == 0) {
        event[0x08] = 2;
        ok = post(&psn, event) == 0 && AXUIElementPerformAction(window, kAXRaiseAction) == kAXErrorSuccess;
    }
    dlclose(sky);
done:
    lua_pushboolean(L, ok); // a request receipt, never confirmation of keyboard focus
    return 1;
}

int luaopen_exact_focus(lua_State *L) { lua_pushcfunction(L, focus); return 1; }
