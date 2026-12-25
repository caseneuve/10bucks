#import <AppKit/AppKit.h>
#import <ApplicationServices/ApplicationServices.h>
#include <libproc.h>
#include "lua.h"
#include "lauxlib.h"

// Positive exceptions for OS desktop/menu surfaces, never app membership rules.
// A missing metadata row, an ordinary window at *any* level, or an unknown
// owner is not evidence that a Desktop is safe to remove.
static bool shellSurface(pid_t pid, NSInteger layer, NSInteger wid) {
    if (pid == getpid()) {
        return (layer == CGWindowLevelForKey(kCGOverlayWindowLevelKey) ||
                layer == CGWindowLevelForKey(kCGScreenSaverWindowLevelKey)) &&
            [[NSApp windowWithWindowNumber:wid] isKindOfClass:NSClassFromString(@"HSCanvasWindow")];
    }
    char path[PROC_PIDPATHINFO_MAXSIZE] = {0};
    if (proc_pidpath(pid,path,sizeof(path)) <= 0) return false;
    if (!strcmp(path,"/System/Library/PrivateFrameworks/SkyLight.framework/Versions/A/Resources/WindowServer")) return layer != 0;
    if (!strcmp(path,"/System/Library/CoreServices/Dock.app/Contents/MacOS/Dock") ||
        !strcmp(path,"/System/Library/CoreServices/NotificationCenter.app/Contents/MacOS/NotificationCenter")) return layer < 0;
    if (!strcmp(path,"/System/Library/CoreServices/AccessibilityUIServer.app/Contents/MacOS/AccessibilityUIServer"))
        return layer == CGWindowLevelForKey(kCGFloatingWindowLevelKey);
    return !strcmp(path,"/System/Library/CoreServices/ControlCenter.app/Contents/MacOS/ControlCenter") &&
        layer == CGWindowLevelForKey(kCGStatusWindowLevelKey);
}
// Return off-screen non-shell identities for the Lua ownership check. No
// surface can disappear from this inventory merely because it is off screen.
static int offscreenMembers(lua_State *L) {
    luaL_checktype(L,1,LUA_TTABLE);
    NSMutableSet *members=[NSMutableSet set];
    size_t count=lua_rawlen(L,1);
    for (size_t i=1;i<=count;i++) {
        lua_rawgeti(L,1,i); [members addObject:@(luaL_checkinteger(L,-1))]; lua_pop(L,1);
    }
    CFArrayRef rows=CGWindowListCopyWindowInfo(kCGWindowListOptionAll,kCGNullWindowID);
    lua_newtable(L);
    bool complete=rows && count>0;
    for (NSDictionary *row in (__bridge NSArray *)rows) {
        NSNumber *wid=row[(id)kCGWindowNumber];
        if (!wid || ![members containsObject:wid]) continue;
        NSNumber *pid=row[(id)kCGWindowOwnerPID], *layer=row[(id)kCGWindowLayer];
        if (!pid || pid.intValue<=0 || !layer) {complete=false;break;}
        if (!shellSurface(pid.intValue,layer.integerValue,wid.integerValue)) {
            // WindowServer omits kCGWindowIsOnscreen for an off-screen row.
            if ([row[(id)kCGWindowIsOnscreen] boolValue]) {complete=false;break;}
            lua_pushinteger(L,pid.intValue); lua_rawseti(L,-2,wid.integerValue);
        }
        [members removeObject:wid];
    }
    if (rows) CFRelease(rows);
    if (!complete || members.count) {lua_pop(L,1); lua_pushnil(L);} return 1;
}
int luaopen_space_empty(lua_State *L) {
    lua_pushcfunction(L,offscreenMembers);
    return 1;
}
