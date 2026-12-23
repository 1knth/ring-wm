#import "RNInternal.h"

#import <os/lock.h>
#import <strings.h>

#pragma mark - Displays

static NSString *const kDisplayIdentifierKey = @"Display Identifier";
static NSString *const kSpacesKey = @"Spaces";
static NSString *const kCurrentSpaceKey = @"Current Space";

typedef struct {
    char identifier[64];
    char uuid[64];
} RNDisplayCacheEntry;

static os_unfair_lock displayCacheLock = OS_UNFAIR_LOCK_INIT;
static RNDisplayCacheEntry displayCache[16];
static size_t displayCacheCount = 0;

static void update_display_cache_from_strings(const RNDisplay *displays, size_t count)
{
    size_t stored = 0;
    RNDisplayCacheEntry next[16];
    for (size_t i = 0; i < count && stored < 16; i++) {
        size_t idLen = strlen(displays[i].identifier);
        size_t uuidLen = strlen(displays[i].uuid);
        if (idLen >= sizeof(next[0].identifier) || uuidLen >= sizeof(next[0].uuid)) continue;
        memcpy(next[stored].identifier, displays[i].identifier, idLen + 1);
        memcpy(next[stored].uuid, displays[i].uuid, uuidLen + 1);
        stored++;
    }
    os_unfair_lock_lock(&displayCacheLock);
    memcpy(displayCache, next, stored * sizeof(RNDisplayCacheEntry));
    displayCacheCount = stored;
    os_unfair_lock_unlock(&displayCacheLock);
}

static CFStringRef cached_managed_display_identifier(const char *display)
{
    char matched[64];
    bool found = false;
    os_unfair_lock_lock(&displayCacheLock);
    for (size_t i = 0; i < displayCacheCount; i++) {
        if (strcasecmp(displayCache[i].identifier, display) == 0 || strcasecmp(displayCache[i].uuid, display) == 0) {
            memcpy(matched, displayCache[i].identifier, sizeof(matched));
            found = true;
            break;
        }
    }
    os_unfair_lock_unlock(&displayCacheLock);
    return found ? CFStringCreateWithCString(kCFAllocatorDefault, matched, kCFStringEncodingUTF8) : NULL;
}

// SLSCopyManagedDisplaySpaces reports "Main" for the one entry it has while displays do not have separate Spaces.
CFStringRef rn_copy_real_display_uuid(CFStringRef identifier, CGDirectDisplayID *displayID)
{
    *displayID = 0;
    if (CFEqual(identifier, CFSTR("Main"))) {
        CGDirectDisplayID main = CGMainDisplayID();
        CFUUIDRef uuid = CGDisplayCreateUUIDFromDisplayID(main);
        if (!uuid) return CFRetain(identifier);  // the main display is going away
        CFStringRef string = CFUUIDCreateString(kCFAllocatorDefault, uuid);
        CFRelease(uuid);
        if (!string) return CFRetain(identifier);
        *displayID = main;
        return string;
    }
    CFUUIDRef uuid = CFUUIDCreateFromString(kCFAllocatorDefault, identifier);
    if (uuid) {
        *displayID = CGDisplayGetDisplayIDFromUUID(uuid);
        CFRelease(uuid);
    }
    return CFRetain(identifier);
}

static NSArray<NSDictionary *> *managed_display_entries(void)
{
    const RNFunctions *f = rn_fn();
    int32_t cid = rn_main_connection();
    if (!cid || !f->SLSCopyManagedDisplaySpaces) return nil;
    NSArray *managed = CFBridgingRelease(f->SLSCopyManagedDisplaySpaces(cid));
    if (![managed isKindOfClass:NSArray.class]) return nil;
    NSMutableArray<NSDictionary *> *entries = [NSMutableArray arrayWithCapacity:managed.count];
    for (id entry in managed) {
        if (![entry isKindOfClass:NSDictionary.class]) continue;
        if (![entry[kDisplayIdentifierKey] isKindOfClass:NSString.class]) continue;
        [entries addObject:entry];
    }
    return entries;
}

static uint64_t space_id_from_dict(NSDictionary *space)
{
    uint64_t sid = rn_number_u64((__bridge CFTypeRef)space[@"id64"]);
    if (!sid) sid = rn_number_u64((__bridge CFTypeRef)space[@"ManagedSpaceID"]);
    return sid;
}

static NSString *space_uuid_from_dict(NSDictionary *space)
{
    id uuid = space[@"uuid"];
    return [uuid isKindOfClass:NSString.class] ? uuid : @"";
}

static NSArray<NSNumber *> *space_ids_of_entry(NSDictionary *entry)
{
    NSArray *spaces = entry[kSpacesKey];
    if (![spaces isKindOfClass:NSArray.class]) return @[];
    NSMutableArray<NSNumber *> *ids = [NSMutableArray arrayWithCapacity:spaces.count];
    for (NSDictionary *space in spaces) {
        if (![space isKindOfClass:NSDictionary.class]) continue;
        uint64_t sid = space_id_from_dict(space);
        if (sid) [ids addObject:@(sid)];
    }
    return ids;
}

CFArrayRef rn_copy_all_space_ids_array(void)
{
    const RNFunctions *f = rn_fn();
    int32_t cid = rn_main_connection();
    if (!cid || !f->SLSCopyManagedDisplaySpaces) return NULL;
    @autoreleasepool {
        NSArray *managed = CFBridgingRelease(f->SLSCopyManagedDisplaySpaces(cid));
        if (![managed isKindOfClass:NSArray.class]) return NULL;
        NSMutableArray *ids = [NSMutableArray arrayWithCapacity:16];
        for (id entry in managed) {
            if (![entry isKindOfClass:NSDictionary.class]) continue;
            NSArray *spaces = ((NSDictionary *)entry)[kSpacesKey];
            if (![spaces isKindOfClass:NSArray.class]) continue;
            for (id space in spaces) {
                if (![space isKindOfClass:NSDictionary.class]) continue;
                id num = ((NSDictionary *)space)[@"id64"];
                if (!num || !rn_number_u64((__bridge CFTypeRef)num)) {
                    num = ((NSDictionary *)space)[@"ManagedSpaceID"];
                }
                if (num && rn_number_u64((__bridge CFTypeRef)num)) [ids addObject:num];
            }
        }
        return CFBridgingRetain(ids);
    }
}

static bool display_matches(NSString *identifier, NSString *wanted)
{
    if ([identifier caseInsensitiveCompare:wanted] == NSOrderedSame) return true;
    CGDirectDisplayID displayID = 0;
    NSString *uuid = CFBridgingRelease(rn_copy_real_display_uuid((__bridge CFStringRef)identifier, &displayID));
    return [uuid caseInsensitiveCompare:wanted] == NSOrderedSame;
}

CFStringRef rn_copy_managed_display_identifier(const char *display)
{
    if (!display || !*display) return NULL;
    CFStringRef cached = cached_managed_display_identifier(display);
    if (cached) return cached;
    @autoreleasepool {
        NSString *wanted = [NSString stringWithUTF8String:display];
        if (!wanted.length) return NULL;
        NSArray<NSDictionary *> *entries = managed_display_entries();
        RNDisplayCacheEntry next[16];
        size_t stored = 0;
        NSString *matched = nil;
        for (NSDictionary *entry in entries) {
            NSString *identifier = entry[kDisplayIdentifierKey];
            CGDirectDisplayID displayID = 0;
            NSString *uuid = CFBridgingRelease(rn_copy_real_display_uuid((__bridge CFStringRef)identifier, &displayID));
            if (stored < 16) {
                const char *idC = identifier.UTF8String;
                const char *uuidC = uuid.UTF8String;
                size_t idLen = idC ? strlen(idC) : 0;
                size_t uuidLen = uuidC ? strlen(uuidC) : 0;
                if (idLen > 0 && idLen < sizeof(next[0].identifier) && uuidLen > 0 && uuidLen < sizeof(next[0].uuid)) {
                    memcpy(next[stored].identifier, idC, idLen + 1);
                    memcpy(next[stored].uuid, uuidC, uuidLen + 1);
                    stored++;
                }
            }
            if (!matched && ([identifier caseInsensitiveCompare:wanted] == NSOrderedSame
                             || [uuid caseInsensitiveCompare:wanted] == NSOrderedSame)) {
                matched = identifier;
            }
        }
        if (stored > 0) {
            os_unfair_lock_lock(&displayCacheLock);
            memcpy(displayCache, next, stored * sizeof(RNDisplayCacheEntry));
            displayCacheCount = stored;
            os_unfair_lock_unlock(&displayCacheLock);
        }
        return matched ? CFBridgingRetain(matched) : NULL;
    }
}

static RNSpaceType space_type_from_raw(int32_t raw)
{
    switch (raw) {
    case RNSpaceTypeUser: return RNSpaceTypeUser;
    case RNSpaceTypeSystem: return RNSpaceTypeSystem;
    case RNSpaceTypeFullscreen: return RNSpaceTypeFullscreen;
    default: return RNSpaceTypeUnknown;
    }
}

static RNSpaceType space_type(int32_t cid, uint64_t spaceID)
{
    const RNFunctions *f = rn_fn();
    if (!cid || !spaceID || !f->SLSSpaceGetType) return RNSpaceTypeUnknown;
    return space_type_from_raw(f->SLSSpaceGetType(cid, spaceID));
}

static RNSpaceType space_type_from_dict(NSDictionary *space, int32_t cid, uint64_t sid)
{
    id rawType = space[@"type"];
    if ([rawType isKindOfClass:NSNumber.class]) {
        return space_type_from_raw([(NSNumber *)rawType intValue]);
    }
    return space_type(cid, sid);
}

static uint64_t current_space_of_entry(NSDictionary *entry, int32_t cid, NSString *identifier)
{
    id current = entry[kCurrentSpaceKey];
    if ([current isKindOfClass:NSDictionary.class]) {
        uint64_t sid = space_id_from_dict((NSDictionary *)current);
        if (sid) return sid;
    }
    const RNFunctions *f = rn_fn();
    return f->SLSManagedDisplayGetCurrentSpace ? f->SLSManagedDisplayGetCurrentSpace(cid, (__bridge CFStringRef)identifier) : 0;
}

RNSpaceType rn_space_type(uint64_t spaceID)
{
    return space_type(rn_main_connection(), spaceID);
}

RNStatus rn_copy_displays(RNDisplayList *out)
{
    if (!out) return RNStatusInvalidArgument;
    *out = (RNDisplayList){0};
    const RNFunctions *f = rn_fn();
    int32_t cid = rn_main_connection();
    if (!cid || !f->SLSCopyManagedDisplaySpaces || !f->SLSManagedDisplayGetCurrentSpace) return RNStatusUnavailable;

    @autoreleasepool {
        NSArray<NSDictionary *> *entries = managed_display_entries();
        if (!entries) return RNStatusFailed;

        NSMutableArray<NSString *> *uuids = [NSMutableArray arrayWithCapacity:entries.count];
        CGDirectDisplayID *displayIDs = calloc(entries.count ? entries.count : 1, sizeof(CGDirectDisplayID));
        size_t *spaceCounts = calloc(entries.count ? entries.count : 1, sizeof(size_t));
        if (!displayIDs || !spaceCounts) {
            free(displayIDs);
            free(spaceCounts);
            return RNStatusNoMemory;
        }
        size_t spaceTotal = 0;
        size_t stringBytes = 0;
        for (NSUInteger i = 0; i < entries.count; i++) {
            NSString *identifier = entries[i][kDisplayIdentifierKey];
            NSString *uuid = CFBridgingRelease(rn_copy_real_display_uuid((__bridge CFStringRef)identifier, &displayIDs[i]));
            [uuids addObject:uuid];
            NSArray *rawSpaces = entries[i][kSpacesKey];
            size_t count = 0;
            if ([rawSpaces isKindOfClass:NSArray.class]) {
                for (id item in rawSpaces) {
                    if (![item isKindOfClass:NSDictionary.class] || !space_id_from_dict((NSDictionary *)item)) continue;
                    count++;
                    stringBytes += strlen(space_uuid_from_dict((NSDictionary *)item).UTF8String) + 1;
                }
            }
            spaceCounts[i] = count;
            spaceTotal += count;
            stringBytes += strlen(identifier.UTF8String) + 1 + strlen(uuid.UTF8String) + 1;
        }

        size_t displayBytes = entries.count * sizeof(RNDisplay);
        size_t spaceBytes = spaceTotal * sizeof(RNSpace);
        uint8_t *block = calloc(1, displayBytes + spaceBytes + stringBytes + 1);
        if (!block) {
            free(displayIDs);
            free(spaceCounts);
            return RNStatusNoMemory;
        }
        RNDisplay *displays = (RNDisplay *)block;
        RNSpace *spaces = (RNSpace *)(block + displayBytes);
        char *strings = (char *)(block + displayBytes + spaceBytes);

        for (NSUInteger i = 0; i < entries.count; i++) {
            NSDictionary *entry = entries[i];
            NSString *identifier = entry[kDisplayIdentifierKey];
            RNDisplay *display = &displays[i];

            const char *idC = identifier.UTF8String;
            size_t length = strlen(idC) + 1;
            memcpy(strings, idC, length);
            display->identifier = strings;
            strings += length;
            const char *uuidC = uuids[i].UTF8String;
            length = strlen(uuidC) + 1;
            memcpy(strings, uuidC, length);
            display->uuid = strings;
            strings += length;

            display->displayID = displayIDs[i];
            display->currentSpaceID = current_space_of_entry(entry, cid, identifier);
            display->spaces = spaces;
            display->spaceCount = spaceCounts[i];
            NSArray *rawSpaces = entry[kSpacesKey];
            if ([rawSpaces isKindOfClass:NSArray.class]) {
                for (id item in rawSpaces) {
                    if (![item isKindOfClass:NSDictionary.class]) continue;
                    NSDictionary *spaceDict = (NSDictionary *)item;
                    uint64_t sid = space_id_from_dict(spaceDict);
                    if (!sid) continue;
                    spaces->spaceID = sid;
                    spaces->type = space_type_from_dict(spaceDict, cid, sid);
                    const char *spaceUUID = space_uuid_from_dict(spaceDict).UTF8String;
                    length = strlen(spaceUUID) + 1;
                    memcpy(strings, spaceUUID, length);
                    spaces->uuid = strings;
                    strings += length;
                    spaces++;
                }
            }
        }
        update_display_cache_from_strings(displays, entries.count);
        free(displayIDs);
        free(spaceCounts);
        out->displays = displays;
        out->count = entries.count;
        return RNStatusSuccess;
    }
}

void rn_display_list_free(RNDisplayList *list)
{
    if (!list) return;
    free((void *)list->displays);
    *list = (RNDisplayList){0};
}

uint64_t rn_display_current_space(const char *display)
{
    const RNFunctions *f = rn_fn();
    int32_t cid = rn_main_connection();
    if (!cid || !f->SLSManagedDisplayGetCurrentSpace) return 0;
    CFStringRef identifier = rn_copy_managed_display_identifier(display);
    if (!identifier) return 0;
    uint64_t sid = f->SLSManagedDisplayGetCurrentSpace(cid, identifier);
    CFRelease(identifier);
    return sid;
}

uint64_t rn_active_space(void)
{
    const RNFunctions *f = rn_fn();
    int32_t cid = rn_main_connection();
    if (!cid || !f->SLSGetActiveSpace) return 0;
    return f->SLSGetActiveSpace(cid);
}

#pragma mark - Spaces of a window

// Selector 0x7: the window's Spaces whether or not they are current (yabai).
static NSArray *copy_spaces_for_window(uint32_t windowID)
{
    const RNFunctions *f = rn_fn();
    int32_t cid = rn_main_connection();
    if (!cid || !windowID || !f->SLSCopySpacesForWindows) return nil;
    CFArrayRef windows = rn_create_window_array(&windowID, 1);
    if (!windows) return nil;
    NSArray *spaces = CFBridgingRelease(f->SLSCopySpacesForWindows(cid, 0x7, windows));
    CFRelease(windows);
    return [spaces isKindOfClass:NSArray.class] ? spaces : @[];
}

uint64_t rn_window_space(uint32_t windowID)
{
    @autoreleasepool {
        NSArray *spaces = copy_spaces_for_window(windowID);
        return spaces.count ? rn_number_u64((__bridge CFTypeRef)spaces[0]) : 0;
    }
}

RNStatus rn_copy_window_spaces(uint32_t windowID, RNSpaceIDList *out)
{
    if (!out) return RNStatusInvalidArgument;
    *out = (RNSpaceIDList){0};
    if (!windowID) return RNStatusInvalidArgument;
    if (!rn_main_connection() || !rn_fn()->SLSCopySpacesForWindows) return RNStatusUnavailable;
    @autoreleasepool {
        NSArray *spaces = copy_spaces_for_window(windowID);
        if (!spaces) return RNStatusNoMemory;
        if (!spaces.count) return RNStatusSuccess;
        uint64_t *ids = calloc(spaces.count, sizeof(uint64_t));
        if (!ids) return RNStatusNoMemory;
        size_t count = 0;
        for (id sid in spaces) {
            uint64_t value = rn_number_u64((__bridge CFTypeRef)sid);
            if (value) ids[count++] = value;
        }
        out->ids = ids;
        out->count = count;
        return RNStatusSuccess;
    }
}

void rn_space_id_list_free(RNSpaceIDList *list)
{
    if (!list) return;
    free(list->ids);
    *list = (RNSpaceIDList){0};
}

#pragma mark - Windows of a Space

bool rn_window_listed(RNWindowListOptions options, uint32_t parentID, int32_t level, uint64_t tags, uint64_t attributes)
{
    if (!(options & RNWindowListAnyKind) && !rn_is_document(parentID, tags)) return false;
    if ((options & RNWindowListStandardLevels) && level != 0 && level != 3 && level != 8) return false;
    if (rn_is_shown(attributes, tags)) return true;
    bool minimized = rn_is_minimized(attributes, tags);
    bool hidden = rn_is_app_hidden(attributes, tags);
    if (minimized && (options & RNWindowListMinimized)) return true;
    if (hidden && (options & RNWindowListAppHidden)) return true;
    return !minimized && !hidden && (options & RNWindowListOrderedOut);
}

static size_t next_pow2(size_t n)
{
    size_t cap = 16;
    while (cap < n) cap <<= 1;
    return cap;
}

static RNStatus copy_space_windows_array(CFArrayRef spaces, pid_t ownerPid, RNWindowListOptions options, RNWindowIDList *out)
{
    if (!rn_capabilities().spaces) return RNStatusUnavailable;
    if (!spaces || CFArrayGetCount(spaces) == 0) return RNStatusSuccess;

    const RNFunctions *f = rn_fn();
    int32_t cid = rn_main_connection();
    int32_t owner = 0;
    if (ownerPid) {
        owner = rn_connection_for_pid(ownerPid);
        if (!owner) return RNStatusNotFound;
    }

    uint32_t query = (options & (RNWindowListMinimized | RNWindowListAppHidden | RNWindowListOrderedOut)) ? 0x7 : 0x2;
    uint64_t setTags = 0;
    uint64_t clearTags = 0;
    CFArrayRef windows = f->SLSCopyWindowsWithOptionsAndTags(cid, (uint32_t)owner, spaces, query, &setTags, &clearTags);
    if (!windows) return RNStatusSuccess;

    CFIndex count = CFArrayGetCount(windows);
    if (count == 0) {
        CFRelease(windows);
        return RNStatusSuccess;
    }
    uint32_t *ids = calloc((size_t)count, sizeof(uint32_t));
    if (!ids) {
        CFRelease(windows);
        return RNStatusNoMemory;
    }

    size_t setCap = next_pow2((size_t)count * 2);
    uint32_t stackSeen[256];
    uint32_t *seen = setCap <= 256 ? stackSeen : calloc(setCap, sizeof(uint32_t));
    if (seen == stackSeen) memset(stackSeen, 0, setCap * sizeof(uint32_t));
    if (!seen) {
        free(ids);
        CFRelease(windows);
        return RNStatusNoMemory;
    }
    size_t mask = setCap - 1;

    size_t found = 0;
    CFTypeRef result = f->SLSWindowQueryWindows(cid, windows, (int32_t)count);
    CFTypeRef iterator = result ? f->SLSWindowQueryResultCopyWindows(result) : NULL;
    while (iterator && f->SLSWindowIteratorAdvance(iterator) && found < (size_t)count) {
        uint32_t wid = f->SLSWindowIteratorGetWindowID(iterator);
        if (!wid || !rn_window_listed(options, f->SLSWindowIteratorGetParentID(iterator), f->SLSWindowIteratorGetLevel(iterator),
                                      f->SLSWindowIteratorGetTags(iterator), f->SLSWindowIteratorGetAttributes(iterator))) {
            continue;
        }
        size_t slot = (size_t)(wid * 2654435761u) & mask;
        bool duplicate = false;
        while (seen[slot] != 0) {
            if (seen[slot] == wid) {
                duplicate = true;
                break;
            }
            slot = (slot + 1) & mask;
        }
        if (!duplicate) {
            seen[slot] = wid;
            ids[found++] = wid;
        }
    }
    if (seen != stackSeen) free(seen);
    if (iterator) CFRelease(iterator);
    if (result) CFRelease(result);
    CFRelease(windows);

    if (found == 0) {
        free(ids);
        return RNStatusSuccess;
    }
    out->ids = ids;
    out->count = found;
    return RNStatusSuccess;
}

RNStatus rn_copy_space_windows(const uint64_t *spaceIDs, size_t spaceCount, pid_t ownerPid,
                               RNWindowListOptions options, RNWindowIDList *out)
{
    if (!out) return RNStatusInvalidArgument;
    *out = (RNWindowIDList){0};
    if (spaceCount && !spaceIDs) return RNStatusInvalidArgument;
    if (!rn_capabilities().spaces) return RNStatusUnavailable;
    if (!spaceCount) return RNStatusSuccess;

    CFArrayRef spaces = rn_create_space_array(spaceIDs, spaceCount);
    if (!spaces) return RNStatusNoMemory;
    RNStatus status = copy_space_windows_array(spaces, ownerPid, options, out);
    CFRelease(spaces);
    return status;
}

RNStatus rn_copy_all_space_windows(pid_t ownerPid, RNWindowListOptions options, RNWindowIDList *out)
{
    if (!out) return RNStatusInvalidArgument;
    *out = (RNWindowIDList){0};
    if (!rn_capabilities().spaces) return RNStatusUnavailable;
    CFArrayRef spaces = rn_copy_all_space_ids_array();
    if (!spaces) return RNStatusFailed;
    RNStatus status = copy_space_windows_array(spaces, ownerPid, options, out);
    CFRelease(spaces);
    return status;
}

void rn_window_id_list_free(RNWindowIDList *list)
{
    if (!list) return;
    free(list->ids);
    *list = (RNWindowIDList){0};
}

#pragma mark - Bridged operations

RNStatus rn_move_windows_to_space(const uint32_t *windowIDs, size_t count, uint64_t spaceID)
{
    if (!windowIDs || count == 0 || count > INT32_MAX || spaceID == 0) return RNStatusInvalidArgument;
    RNAsyncDispatcher perform = rn_async_dispatcher();
    Class cls = rn_move_operation_class();
    if (!perform || !cls) return RNStatusUnavailable;
    @autoreleasepool {
        NSArray *windows = CFBridgingRelease(rn_create_window_array(windowIDs, count));
        if (!windows) return RNStatusNoMemory;
        id<RNBridgedMoveOperation> operation = [(id<RNBridgedMoveOperation>)[cls alloc] initWithWindows:windows spaceID:spaceID];
        if (!operation) return RNStatusFailed;
        perform((__bridge void *)operation);
        return RNStatusSuccess;
    }
}

static bool window_on_space(uint32_t windowID, uint64_t spaceID)
{
    @autoreleasepool {
        for (id sid in copy_spaces_for_window(windowID)) {
            if (rn_number_u64((__bridge CFTypeRef)sid) == spaceID) return true;
        }
        return false;
    }
}

size_t rn_wait_windows_on_space(const uint32_t *windowIDs, size_t count, uint64_t spaceID, double timeoutSeconds,
                                uint32_t *notArrived)
{
    if (!windowIDs || count == 0) return 0;
    bool *arrived = calloc(count, sizeof(bool));
    size_t remaining = count;
    if (arrived && spaceID) {
        double deadline = rn_now() + (timeoutSeconds > 0 ? timeoutSeconds : 0);
        for (;;) {
            for (size_t i = 0; i < count; i++) {
                if (!arrived[i] && window_on_space(windowIDs[i], spaceID)) {
                    arrived[i] = true;
                    remaining--;
                }
            }
            if (remaining == 0 || rn_now() >= deadline) break;
            usleep(250);
        }
    }
    if (notArrived) {
        size_t n = 0;
        for (size_t i = 0; i < count; i++) {
            if (!arrived || !arrived[i]) notArrived[n++] = windowIDs[i];
        }
    }
    free(arrived);
    return remaining;
}

uint64_t rn_create_space(const char *display, RNStatus *status)
{
    RNStatus result = RNStatusSuccess;
    uint64_t spaceID = 0;
    RNSyncDispatcher perform = rn_sync_dispatcher();
    Class cls = rn_create_operation_class();
    if (!display) {
        result = RNStatusInvalidArgument;
    } else if (!perform || !cls) {
        result = RNStatusUnavailable;
    } else if (!NSApp) {
        result = RNStatusNeedsAppKit;
    } else {
        @autoreleasepool {
            NSString *identifier = CFBridgingRelease(rn_copy_managed_display_identifier(display));
            if (!identifier) {
                result = RNStatusNotFound;
            } else {
                // A user Space (type 0) on the display, as bobrwm's createNativeSpace asks for one.
                NSDictionary *values = @{@"type": @(RNSpaceTypeUser), kDisplayIdentifierKey: identifier};
                id operation = [(id<RNBridgedSpaceCreateOperation>)[cls alloc] initWithOptions:0 values:values];
                id answer = operation ? perform(operation) : nil;
                if ([answer respondsToSelector:@selector(spaceID)]) spaceID = [(id<RNBridgedSpaceIDResult>)answer spaceID];
                if (!spaceID) result = RNStatusFailed;
            }
        }
    }
    if (status) *status = result;
    return spaceID;
}

RNStatus rn_destroy_space(uint64_t spaceID)
{
    if (!spaceID) return RNStatusInvalidArgument;
    Class cls = rn_destroy_operation_class();
    if (!cls || !rn_capabilities().spaces) return RNStatusUnavailable;
    if (!NSApp) return RNStatusNeedsAppKit;

    @autoreleasepool {
        const RNFunctions *f = rn_fn();
        int32_t cid = rn_main_connection();
        NSDictionary *owner = nil;
        NSDictionary *targetSpace = nil;
        for (NSDictionary *entry in managed_display_entries()) {
            NSArray *rawSpaces = entry[kSpacesKey];
            if (![rawSpaces isKindOfClass:NSArray.class]) continue;
            for (id item in rawSpaces) {
                if (![item isKindOfClass:NSDictionary.class]) continue;
                if (space_id_from_dict((NSDictionary *)item) == spaceID) {
                    owner = entry;
                    targetSpace = (NSDictionary *)item;
                    break;
                }
            }
            if (owner) break;
        }
        if (!owner) return RNStatusNotFound;
        if (space_type_from_dict(targetSpace, cid, spaceID) != RNSpaceTypeUser) return RNStatusInvalidArgument;
        if (current_space_of_entry(owner, cid, owner[kDisplayIdentifierKey]) == spaceID) {
            return RNStatusInvalidArgument;
        }
        size_t userSpaces = 0;
        NSArray *ownerSpaces = owner[kSpacesKey];
        if ([ownerSpaces isKindOfClass:NSArray.class]) {
            for (id item in ownerSpaces) {
                if (![item isKindOfClass:NSDictionary.class]) continue;
                uint64_t sid = space_id_from_dict((NSDictionary *)item);
                if (sid && space_type_from_dict((NSDictionary *)item, cid, sid) == RNSpaceTypeUser) userSpaces++;
            }
        }
        if (userSpaces < 2) return RNStatusInvalidArgument;

        // -performWithWMBridgeDelegate hands the operation to AppKit's window coordinator, which only exists once
        // AppKit is set up; from a bare process nothing is removed.
        id<RNBridgedSpaceDestroyOperation> operation = [(id<RNBridgedSpaceDestroyOperation>)[cls alloc] initWithSpaceID:spaceID];
        if (!operation) return RNStatusFailed;
        [operation performWithWMBridgeDelegate];
        return RNStatusSuccess;
    }
}

#pragma mark - Stages

RNStatus rn_space_set_offset(uint64_t spaceID, double dx, double dy)
{
    if (!spaceID || !isfinite(dx) || !isfinite(dy)) return RNStatusInvalidArgument;
    Class cls = rn_transform_operation_class();
    if (!cls || !rn_capabilities().stages) return RNStatusUnavailable;
    if (!NSApp) return RNStatusNeedsAppKit;
    @autoreleasepool {
        id<RNBridgedSpaceTransformOperation> operation =
            [(id<RNBridgedSpaceTransformOperation>)[cls alloc] initWithSpaceID:spaceID
                                                                     transform:CGAffineTransformMakeTranslation(dx, dy)
                                                                       options:0];
        if (!operation) return RNStatusFailed;
        [operation performWithWMBridgeDelegate];
        return RNStatusSuccess;
    }
}

static RNStatus perform_spaces_operation(Class cls, const uint64_t *spaceIDs, size_t count)
{
    if (!spaceIDs || count == 0) return RNStatusInvalidArgument;
    if (!cls || !rn_capabilities().stages) return RNStatusUnavailable;
    if (!NSApp) return RNStatusNeedsAppKit;
    @autoreleasepool {
        NSArray *spaces = CFBridgingRelease(rn_create_space_array(spaceIDs, count));
        if (!spaces) return RNStatusNoMemory;
        id<RNBridgedSpacesOperation> operation = [(id<RNBridgedSpacesOperation>)[cls alloc] initWithSpaces:spaces];
        if (!operation) return RNStatusFailed;
        [operation performWithWMBridgeDelegate];
        return RNStatusSuccess;
    }
}

RNStatus rn_show_spaces(const uint64_t *spaceIDs, size_t count)
{
    return perform_spaces_operation(rn_show_operation_class(), spaceIDs, count);
}

RNStatus rn_hide_spaces(const uint64_t *spaceIDs, size_t count)
{
    return perform_spaces_operation(rn_hide_operation_class(), spaceIDs, count);
}

RNStatus rn_display_set_current_space(const char *display, uint64_t spaceID)
{
    if (!display || !spaceID) return RNStatusInvalidArgument;
    Class cls = rn_set_current_operation_class();
    if (!cls || !rn_capabilities().stages) return RNStatusUnavailable;
    if (!NSApp) return RNStatusNeedsAppKit;
    @autoreleasepool {
        NSString *identifier = CFBridgingRelease(rn_copy_managed_display_identifier(display));
        if (!identifier) return RNStatusNotFound;
        id<RNBridgedSetCurrentSpaceOperation> operation =
            [(id<RNBridgedSetCurrentSpaceOperation>)[cls alloc] initWithDisplayIdentifier:identifier spaceID:spaceID];
        if (!operation) return RNStatusFailed;
        [operation performWithWMBridgeDelegate];
        return RNStatusSuccess;
    }
}

RNStatus rn_space_set_front_process(uint64_t spaceID, pid_t pid)
{
    if (!spaceID || pid <= 0) return RNStatusInvalidArgument;
    Class cls = rn_set_front_operation_class();
    if (!cls || !rn_capabilities().stages) return RNStatusUnavailable;
    if (!NSApp) return RNStatusNeedsAppKit;
    ProcessSerialNumber psn;
    if (!rn_psn_for_pid(pid, &psn)) return RNStatusNotFound;
    @autoreleasepool {
        id<RNBridgedSpaceSetFrontOperation> operation =
            [(id<RNBridgedSpaceSetFrontOperation>)[cls alloc] initWithSpaceID:spaceID psn:psn];
        if (!operation) return RNStatusFailed;
        [operation performWithWMBridgeDelegate];
        return RNStatusSuccess;
    }
}

RNStatus rn_process_assign_to_space(pid_t pid, uint64_t spaceID)
{
    if (pid <= 0) return RNStatusInvalidArgument;
    const RNFunctions *f = rn_fn();
    int32_t cid = rn_main_connection();
    if (!cid || !f->SLSProcessAssignToSpace) return RNStatusUnavailable;
    return f->SLSProcessAssignToSpace(cid, pid, spaceID) == kCGErrorSuccess ? RNStatusSuccess : RNStatusFailed;
}

static size_t append_corner_slivers(CGRect *rects, size_t capacity, CGRect frame, double radius,
                                    double borderH, double borderV, bool isLeft, bool isTop)
{
    double limit = fmin(frame.size.width, frame.size.height) * 0.5;
    double r = fmin(radius, limit);
    if (!isfinite(r) || r <= 0.0) return 0;
    double minBorder = fmin(fmax(borderH, 0.0), fmax(borderV, 0.0));
    bool inwardClip = minBorder < 1.5;
    double rx = inwardClip ? fmax(0.0, r - 0.1) : r + fmax(borderV, 0.0) * 0.5;
    double ry = inwardClip ? fmax(0.0, r - 0.1) : r + fmax(borderH, 0.0) * 0.5;
    int rows = (int)ceil(r);
    double minX = floor(frame.origin.x + 0.5);
    double maxX = floor(CGRectGetMaxX(frame) + 0.5);
    double minY = floor(frame.origin.y + 0.5);
    double maxY = floor(CGRectGetMaxY(frame) + 0.5);
    size_t count = 0;
    for (int y = 0; y < rows && count < capacity; y++) {
        double dy = r - (inwardClip ? (double)y : (y + 0.5));
        double ratio = ry > 0.0 ? dy / ry : 1.0;
        double dx = ratio < 1.0 ? rx * sqrt(fmax(0.0, 1.0 - ratio * ratio)) : 0.0;
        double w = inwardClip ? ceil(r - dx) : floor(r - dx + 0.5);
        if (w < 1.0) continue;
        double x0 = isLeft ? minX : maxX - w;
        double y0 = isTop ? minY + y : maxY - 1.0 - y;
        rects[count++] = CGRectMake(x0, y0, w, 1.0);
    }
    return count;
}

static RNStatus dispatch_space_shape(Class cls, uint64_t spaceID, RNCGSRegionRef _Nullable shape)
{
    @autoreleasepool {
        id<RNBridgedSpaceSetShapeOperation> operation =
            [(id<RNBridgedSpaceSetShapeOperation>)[cls alloc] initWithSpaceID:spaceID shape:shape];
        if (!operation) return RNStatusFailed;
        [operation performWithWMBridgeDelegate];
        return RNStatusSuccess;
    }
}

RNStatus rn_space_set_rounded_clip(uint64_t spaceID,
                                   const RNRoundedClip *_Nullable clips, size_t clipCount,
                                   const RNSpaceWindowRect *_Nullable windows, size_t windowCount)
{
    if (!spaceID) return RNStatusInvalidArgument;
    if (!rn_capabilities().spaceShape) return RNStatusUnavailable;
    if (!NSApp) return RNStatusNeedsAppKit;
    Class cls = rn_set_shape_operation_class();
    const RNOptionalFunctions *opt = rn_opt_fn();
    if (!clips || clipCount == 0) return dispatch_space_shape(cls, spaceID, NULL);

    RNCGSRegionRef totalCutout = NULL;
    for (size_t i = 0; i < clipCount; i++) {
        const RNRoundedClip *clip = &clips[i];
        double minX = floor(clip->frame.origin.x + 0.5);
        double maxX = floor(CGRectGetMaxX(clip->frame) + 0.5);
        double minY = floor(clip->frame.origin.y + 0.5);
        double maxY = floor(CGRectGetMaxY(clip->frame) + 0.5);
        double width = maxX - minX;
        double height = maxY - minY;
        if (width < 1.0 || height < 1.0) continue;
        bool borderless = clip->borderTop <= 0.0 && clip->borderRight <= 0.0
            && clip->borderBottom <= 0.0 && clip->borderLeft <= 0.0;
        double trim = (borderless && width > 6.0 && height > 6.0) ? 2.0 : 0.0;
        CGRect target = CGRectMake(minX + trim, minY + trim, width - 2.0 * trim, height - 2.0 * trim);
        double maxR = fmax(fmax(clip->topLeft, clip->topRight), fmax(clip->bottomRight, clip->bottomLeft));
        double limit = fmin(target.size.width, target.size.height) * 0.5;
        maxR = fmin(maxR, limit);
        if (!isfinite(maxR) || maxR <= 0.0) continue;

        size_t cap = (size_t)ceil(maxR) * 4 + 8;
        CGRect stackRects[256];
        CGRect *rects = cap <= 256 ? stackRects : malloc(cap * sizeof(CGRect));
        if (!rects) {
            if (totalCutout) opt->CGSReleaseRegion(totalCutout);
            return RNStatusNoMemory;
        }
        size_t n = 0;
        CGRect clipBounds = clip->frame;
        if (trim > 0.0) {
            double outH = 80.0;
            double outTop = 60.0;
            double outBottom = 110.0;
            double outerMinX = minX - outH;
            double outerMinY = minY - outTop;
            double outerW = width + 2.0 * outH;
            double outerH = height + outTop + outBottom;
            clipBounds = CGRectMake(outerMinX, outerMinY, outerW, outerH);
            rects[n++] = CGRectMake(outerMinX, outerMinY, outerW, outTop + trim);
            rects[n++] = CGRectMake(outerMinX, maxY - trim, outerW, outBottom + trim);
            rects[n++] = CGRectMake(outerMinX, minY + trim, outH + trim, height - 2.0 * trim);
            rects[n++] = CGRectMake(maxX - trim, minY + trim, outH + trim, height - 2.0 * trim);
        }
        n += append_corner_slivers(rects + n, cap - n, target, clip->topLeft, clip->borderTop, clip->borderLeft, true, true);
        n += append_corner_slivers(rects + n, cap - n, target, clip->topRight, clip->borderTop, clip->borderRight, false, true);
        n += append_corner_slivers(rects + n, cap - n, target, clip->bottomRight, clip->borderBottom, clip->borderRight, false, false);
        n += append_corner_slivers(rects + n, cap - n, target, clip->bottomLeft, clip->borderBottom, clip->borderLeft, true, false);

        RNCGSRegionRef clipCutout = NULL;
        if (n > 0) opt->CGSNewRegionWithRectList(rects, (int32_t)n, &clipCutout);
        if (rects != stackRects) free(rects);
        if (!clipCutout) continue;

        for (size_t j = 0; j < windowCount && clipCutout; j++) {
            if (windows[j].windowID == clip->windowID) continue;
            if (!CGRectIntersectsRect(windows[j].frame, clipBounds)) continue;
            RNCGSRegionRef other = NULL;
            if (opt->CGSNewRegionWithRect(&windows[j].frame, &other) == kCGErrorSuccess && other) {
                RNCGSRegionRef reduced = opt->CGRegionCreateDifferenceWithRegion(clipCutout, other);
                opt->CGSReleaseRegion(other);
                opt->CGSReleaseRegion(clipCutout);
                clipCutout = reduced;
            }
        }
        if (!clipCutout) continue;

        if (!totalCutout) {
            totalCutout = clipCutout;
        } else {
            RNCGSRegionRef merged = opt->CGRegionCreateUnionWithRegion(totalCutout, clipCutout);
            opt->CGSReleaseRegion(totalCutout);
            opt->CGSReleaseRegion(clipCutout);
            totalCutout = merged;
        }
    }

    if (!totalCutout) return dispatch_space_shape(cls, spaceID, NULL);

    CGRect universe = CGRectMake(-500000.0, -500000.0, 1000000.0, 1000000.0);
    RNCGSRegionRef full = NULL;
    RNStatus status = RNStatusFailed;
    if (opt->CGSNewRegionWithRect(&universe, &full) == kCGErrorSuccess && full) {
        RNCGSRegionRef shape = opt->CGRegionCreateDifferenceWithRegion(full, totalCutout);
        opt->CGSReleaseRegion(full);
        if (shape) {
            status = dispatch_space_shape(cls, spaceID, shape);
            opt->CGSReleaseRegion(shape);
        }
    }
    opt->CGSReleaseRegion(totalCutout);
    return status;
}
