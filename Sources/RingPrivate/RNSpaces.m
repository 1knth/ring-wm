#import "RNInternal.h"

#pragma mark - Displays

static NSString *const kDisplayIdentifierKey = @"Display Identifier";
static NSString *const kSpacesKey = @"Spaces";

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

static NSArray<NSNumber *> *space_ids_of_entry(NSDictionary *entry)
{
    NSArray *spaces = entry[kSpacesKey];
    if (![spaces isKindOfClass:NSArray.class]) return @[];
    NSMutableArray<NSNumber *> *ids = [NSMutableArray arrayWithCapacity:spaces.count];
    for (NSDictionary *space in spaces) {
        if (![space isKindOfClass:NSDictionary.class]) continue;
        uint64_t sid = rn_number_u64((__bridge CFTypeRef)space[@"id64"]);
        if (!sid) sid = rn_number_u64((__bridge CFTypeRef)space[@"ManagedSpaceID"]);
        if (sid) [ids addObject:@(sid)];
    }
    return ids;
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
    if (!display) return NULL;
    @autoreleasepool {
        NSString *wanted = [NSString stringWithUTF8String:display];
        if (!wanted.length) return NULL;
        for (NSDictionary *entry in managed_display_entries()) {
            NSString *identifier = entry[kDisplayIdentifierKey];
            if (display_matches(identifier, wanted)) return CFBridgingRetain(identifier);
        }
        return NULL;
    }
}

static RNSpaceType space_type(int32_t cid, uint64_t spaceID)
{
    const RNFunctions *f = rn_fn();
    if (!cid || !spaceID || !f->SLSSpaceGetType) return RNSpaceTypeUnknown;
    switch (f->SLSSpaceGetType(cid, spaceID)) {
    case RNSpaceTypeUser: return RNSpaceTypeUser;
    case RNSpaceTypeSystem: return RNSpaceTypeSystem;
    case RNSpaceTypeFullscreen: return RNSpaceTypeFullscreen;
    default: return RNSpaceTypeUnknown;
    }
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

        // Gather first, then lay everything out in one allocation: displays, Spaces, strings.
        NSMutableArray<NSString *> *uuids = [NSMutableArray arrayWithCapacity:entries.count];
        NSMutableArray<NSArray<NSNumber *> *> *spaceLists = [NSMutableArray arrayWithCapacity:entries.count];
        CGDirectDisplayID *displayIDs = calloc(entries.count ? entries.count : 1, sizeof(CGDirectDisplayID));
        if (!displayIDs) return RNStatusNoMemory;
        size_t spaceTotal = 0;
        size_t stringBytes = 0;
        for (NSUInteger i = 0; i < entries.count; i++) {
            NSString *identifier = entries[i][kDisplayIdentifierKey];
            NSString *uuid = CFBridgingRelease(rn_copy_real_display_uuid((__bridge CFStringRef)identifier, &displayIDs[i]));
            NSArray<NSNumber *> *spaces = space_ids_of_entry(entries[i]);
            [uuids addObject:uuid];
            [spaceLists addObject:spaces];
            spaceTotal += spaces.count;
            stringBytes += strlen(identifier.UTF8String) + 1 + strlen(uuid.UTF8String) + 1;
        }

        size_t displayBytes = entries.count * sizeof(RNDisplay);
        size_t spaceBytes = spaceTotal * sizeof(RNSpace);
        uint8_t *block = calloc(1, displayBytes + spaceBytes + stringBytes + 1);
        if (!block) {
            free(displayIDs);
            return RNStatusNoMemory;
        }
        RNDisplay *displays = (RNDisplay *)block;
        RNSpace *spaces = (RNSpace *)(block + displayBytes);
        char *strings = (char *)(block + displayBytes + spaceBytes);

        for (NSUInteger i = 0; i < entries.count; i++) {
            NSString *identifier = entries[i][kDisplayIdentifierKey];
            RNDisplay *display = &displays[i];

            size_t length = strlen(identifier.UTF8String) + 1;
            memcpy(strings, identifier.UTF8String, length);
            display->identifier = strings;
            strings += length;
            length = strlen(uuids[i].UTF8String) + 1;
            memcpy(strings, uuids[i].UTF8String, length);
            display->uuid = strings;
            strings += length;

            display->displayID = displayIDs[i];
            display->currentSpaceID = f->SLSManagedDisplayGetCurrentSpace(cid, (__bridge CFStringRef)identifier);
            display->spaces = spaces;
            display->spaceCount = spaceLists[i].count;
            for (NSNumber *sid in spaceLists[i]) {
                spaces->spaceID = sid.unsignedLongLongValue;
                spaces->type = space_type(cid, spaces->spaceID);
                spaces++;
            }
        }
        free(displayIDs);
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

static bool listed(RNWindowListOptions options, uint32_t parentID, int32_t level, uint64_t tags, uint64_t attributes)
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

RNStatus rn_copy_space_windows(const uint64_t *spaceIDs, size_t spaceCount, pid_t ownerPid,
                               RNWindowListOptions options, RNWindowIDList *out)
{
    if (!out) return RNStatusInvalidArgument;
    *out = (RNWindowIDList){0};
    if (spaceCount && !spaceIDs) return RNStatusInvalidArgument;
    if (!rn_capabilities().spaces) return RNStatusUnavailable;
    if (!spaceCount) return RNStatusSuccess;

    const RNFunctions *f = rn_fn();
    int32_t cid = rn_main_connection();
    int32_t owner = 0;
    if (ownerPid) {
        owner = rn_connection_for_pid(ownerPid);
        if (!owner) return RNStatusNotFound;
    }

    CFArrayRef spaces = rn_create_space_array(spaceIDs, spaceCount);
    if (!spaces) return RNStatusNoMemory;
    // Option 0x2 lists the windows shown on the Spaces; 0x7 adds those that are not (yabai include_minimized).
    uint32_t query = (options & (RNWindowListMinimized | RNWindowListAppHidden | RNWindowListOrderedOut)) ? 0x7 : 0x2;
    uint64_t setTags = 0;
    uint64_t clearTags = 0;
    CFArrayRef windows = f->SLSCopyWindowsWithOptionsAndTags(cid, (uint32_t)owner, spaces, query, &setTags, &clearTags);
    CFRelease(spaces);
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

    size_t found = 0;
    CFTypeRef result = f->SLSWindowQueryWindows(cid, windows, (int32_t)count);
    CFTypeRef iterator = result ? f->SLSWindowQueryResultCopyWindows(result) : NULL;
    while (iterator && f->SLSWindowIteratorAdvance(iterator) && found < (size_t)count) {
        uint32_t wid = f->SLSWindowIteratorGetWindowID(iterator);
        if (!listed(options, f->SLSWindowIteratorGetParentID(iterator), f->SLSWindowIteratorGetLevel(iterator),
                    f->SLSWindowIteratorGetTags(iterator), f->SLSWindowIteratorGetAttributes(iterator))) {
            continue;
        }
        bool duplicate = false;
        for (size_t i = 0; i < found && !duplicate; i++) duplicate = ids[i] == wid;
        if (!duplicate) ids[found++] = wid;
    }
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

RNStatus rn_copy_all_space_windows(pid_t ownerPid, RNWindowListOptions options, RNWindowIDList *out)
{
    if (!out) return RNStatusInvalidArgument;
    *out = (RNWindowIDList){0};
    RNDisplayList displays;
    RNStatus status = rn_copy_displays(&displays);
    if (status != RNStatusSuccess) return status;
    size_t total = 0;
    for (size_t i = 0; i < displays.count; i++) total += displays.displays[i].spaceCount;
    uint64_t *spaceIDs = calloc(total ? total : 1, sizeof(uint64_t));
    if (!spaceIDs) {
        rn_display_list_free(&displays);
        return RNStatusNoMemory;
    }
    size_t n = 0;
    for (size_t i = 0; i < displays.count; i++) {
        for (size_t j = 0; j < displays.displays[i].spaceCount; j++) spaceIDs[n++] = displays.displays[i].spaces[j].spaceID;
    }
    rn_display_list_free(&displays);
    status = rn_copy_space_windows(spaceIDs, n, ownerPid, options, out);
    free(spaceIDs);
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
        for (NSDictionary *entry in managed_display_entries()) {
            if ([space_ids_of_entry(entry) containsObject:@(spaceID)]) owner = entry;
        }
        if (!owner) return RNStatusNotFound;
        if (space_type(cid, spaceID) != RNSpaceTypeUser) return RNStatusInvalidArgument;
        if (f->SLSManagedDisplayGetCurrentSpace(cid, (__bridge CFStringRef)owner[kDisplayIdentifierKey]) == spaceID) {
            return RNStatusInvalidArgument;
        }
        size_t userSpaces = 0;
        for (NSNumber *sid in space_ids_of_entry(owner)) {
            if (space_type(cid, sid.unsignedLongLongValue) == RNSpaceTypeUser) userSpaces++;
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
