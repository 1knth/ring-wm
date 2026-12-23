#import "RNInternal.h"

#import <dlfcn.h>
#import <mach-o/dyld.h>
#import <mach-o/loader.h>
#import <mach-o/nlist.h>
#import <mach/mach_time.h>
#import <objc/runtime.h>

static const char *const kSkyLightImage = "/System/Library/PrivateFrameworks/SkyLight.framework/Versions/A/SkyLight";
static const char *const kAsyncDispatcherSymbol =
    "__ZL54SLSPerformAsynchronousBridgedWindowManagementOperationP47SLSAsynchronousBridgedWindowManagementOperation";
static const char *const kSyncDispatcherSymbol =
    "__ZL54_SLSPerformSynchronousBridgedWindowManagementOperationP46SLSSynchronousBridgedWindowManagementOperation";

#pragma mark - Function table

static void *resolve_symbol(void *skyLight, const char *name)
{
    void *sym = skyLight ? dlsym(skyLight, name) : NULL;
    return sym ? sym : dlsym(RTLD_DEFAULT, name);
}

static void *skylight_handle(void)
{
    static void *handle;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        handle = dlopen(kSkyLightImage, RTLD_LAZY | RTLD_NOLOAD);
    });
    return handle;
}

const RNFunctions *rn_fn(void)
{
    static RNFunctions functions;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        void *sl = skylight_handle();
#define DK_RESOLVE(name, ret, params) functions.name = (ret(*) params)resolve_symbol(sl, #name);
        DK_PRIVATE_FUNCTIONS(DK_RESOLVE)
#undef DK_RESOLVE
    });
    return &functions;
}

const RNOptionalFunctions *rn_opt_fn(void)
{
    static RNOptionalFunctions functions;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        void *sl = skylight_handle();
#define DK_RESOLVE(name, ret, params) functions.name = (ret(*) params)resolve_symbol(sl, #name);
        DK_OPTIONAL_PRIVATE_FUNCTIONS(DK_RESOLVE)
#undef DK_RESOLVE
    });
    return &functions;
}

#pragma mark - SkyLight symbol table

typedef struct {
    const char *strings;
    const struct nlist_64 *symbols;
    uint32_t count;
    intptr_t slide;
} RNSymbolTable;

// The Mach-O walk yabai (macho_find_symbol) and mimi use: SkyLight's LC_SYMTAB, located through __LINKEDIT in
// memory (also inside the dyld shared cache), still lists the non-exported C++ statics.
static const RNSymbolTable *skylight_symbol_table(void)
{
    static RNSymbolTable table;
    static bool found;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        const struct mach_header_64 *header = NULL;
        intptr_t slide = 0;
        for (uint32_t i = 0; i < _dyld_image_count(); i++) {
            const char *name = _dyld_get_image_name(i);
            if (name && strcmp(name, kSkyLightImage) == 0) {
                header = (const struct mach_header_64 *)_dyld_get_image_header(i);
                slide = _dyld_get_image_vmaddr_slide(i);
                break;
            }
        }
        if (!header || header->magic != MH_MAGIC_64) return;

        const struct segment_command_64 *linkedit = NULL;
        const struct symtab_command *symtab = NULL;
        const uint8_t *cursor = (const uint8_t *)header + sizeof(struct mach_header_64);
        for (uint32_t i = 0; i < header->ncmds; i++) {
            const struct load_command *command = (const struct load_command *)cursor;
            if (command->cmd == LC_SEGMENT_64
                && strncmp(((const struct segment_command_64 *)command)->segname, SEG_LINKEDIT, 16) == 0) {
                linkedit = (const struct segment_command_64 *)command;
            } else if (command->cmd == LC_SYMTAB) {
                symtab = (const struct symtab_command *)command;
            }
            cursor += command->cmdsize;
        }
        if (!linkedit || !symtab) return;

        const uint8_t *base = (const uint8_t *)(uintptr_t)(linkedit->vmaddr - linkedit->fileoff + (uint64_t)slide);
        table.strings = (const char *)(base + symtab->stroff);
        table.symbols = (const struct nlist_64 *)(base + symtab->symoff);
        table.count = symtab->nsyms;
        table.slide = slide;
        found = true;
    });
    return found ? &table : NULL;
}

void *rn_skylight_symbol(const char *mangledName)
{
    const RNSymbolTable *table = skylight_symbol_table();
    if (!table || !mangledName || !*mangledName) return NULL;
    for (uint32_t i = 0; i < table->count; i++) {
        const struct nlist_64 *symbol = &table->symbols[i];
        if ((symbol->n_type & N_STAB) || symbol->n_value == 0) continue;
        if (strcmp(table->strings + symbol->n_un.n_strx, mangledName) == 0) {
            return (void *)(uintptr_t)(symbol->n_value + (uint64_t)table->slide);
        }
    }
    return NULL;
}

static void resolve_dispatchers(RNAsyncDispatcher *asyncOut, RNSyncDispatcher *syncOut)
{
    static RNAsyncDispatcher cachedAsync;
    static RNSyncDispatcher cachedSync;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        const RNSymbolTable *table = skylight_symbol_table();
        if (!table) return;
        for (uint32_t i = 0; i < table->count && (!cachedAsync || !cachedSync); i++) {
            const struct nlist_64 *symbol = &table->symbols[i];
            if ((symbol->n_type & N_STAB) || symbol->n_value == 0) continue;
            const char *name = table->strings + symbol->n_un.n_strx;
            if (!cachedAsync && strcmp(name, kAsyncDispatcherSymbol) == 0) {
                cachedAsync = (RNAsyncDispatcher)(uintptr_t)(symbol->n_value + (uint64_t)table->slide);
            } else if (!cachedSync && strcmp(name, kSyncDispatcherSymbol) == 0) {
                cachedSync = (RNSyncDispatcher)(uintptr_t)(symbol->n_value + (uint64_t)table->slide);
            }
        }
    });
    if (asyncOut) *asyncOut = cachedAsync;
    if (syncOut) *syncOut = cachedSync;
}

RNAsyncDispatcher rn_async_dispatcher(void)
{
    RNAsyncDispatcher dispatcher = NULL;
    resolve_dispatchers(&dispatcher, NULL);
    return dispatcher;
}

RNSyncDispatcher rn_sync_dispatcher(void)
{
    RNSyncDispatcher dispatcher = NULL;
    resolve_dispatchers(NULL, &dispatcher);
    return dispatcher;
}

#pragma mark - Bridged operation classes

static Class class_with_selectors(const char *name, SEL first, SEL second)
{
    Class cls = objc_getClass(name);
    if (!cls) return Nil;
    if (![cls instancesRespondToSelector:first]) return Nil;
    if (second && ![cls instancesRespondToSelector:second]) return Nil;
    return cls;
}

Class rn_move_operation_class(void)
{
    static Class cls;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        cls = class_with_selectors("SLSBridgedMoveWindowsToManagedSpaceOperation", @selector(initWithWindows:spaceID:), NULL);
    });
    return cls;
}

Class rn_create_operation_class(void)
{
    static Class cls;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        cls = class_with_selectors("SLSBridgedSpaceCreateOperation", @selector(initWithOptions:values:), NULL);
    });
    return cls;
}

Class rn_destroy_operation_class(void)
{
    static Class cls;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        cls = class_with_selectors("SLSBridgedSpaceDestroyOperation", @selector(initWithSpaceID:),
                                   @selector(performWithWMBridgeDelegate));
    });
    return cls;
}

Class rn_transform_operation_class(void)
{
    static Class cls;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        cls = class_with_selectors("SLSBridgedSpaceSetTransformOperation", @selector(initWithSpaceID:transform:options:),
                                   @selector(performWithWMBridgeDelegate));
    });
    return cls;
}

Class rn_show_operation_class(void)
{
    static Class cls;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        cls = class_with_selectors("SLSBridgedShowSpacesOperation", @selector(initWithSpaces:),
                                   @selector(performWithWMBridgeDelegate));
    });
    return cls;
}

Class rn_hide_operation_class(void)
{
    static Class cls;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        cls = class_with_selectors("SLSBridgedHideSpacesOperation", @selector(initWithSpaces:),
                                   @selector(performWithWMBridgeDelegate));
    });
    return cls;
}

Class rn_set_current_operation_class(void)
{
    static Class cls;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        cls = class_with_selectors("SLSBridgedManagedDisplaySetCurrentSpaceOperation",
                                   @selector(initWithDisplayIdentifier:spaceID:), @selector(performWithWMBridgeDelegate));
    });
    return cls;
}

Class rn_set_front_operation_class(void)
{
    static Class cls;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        cls = class_with_selectors("SLSBridgedSpaceSetFrontPSNOperation", @selector(initWithSpaceID:psn:),
                                   @selector(performWithWMBridgeDelegate));
    });
    return cls;
}

Class rn_set_shape_operation_class(void)
{
    static Class cls;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        cls = class_with_selectors("SLSBridgedSpaceSetShapeOperation", @selector(initWithSpaceID:shape:),
                                   @selector(performWithWMBridgeDelegate));
    });
    return cls;
}

#pragma mark - Capabilities

RNCapabilities rn_capabilities(void)
{
    static RNCapabilities resolved;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        const RNFunctions *f = rn_fn();
        resolved.connection = rn_main_connection() != 0;
        resolved.spaces = resolved.connection && f->SLSCopyManagedDisplaySpaces && f->SLSManagedDisplayGetCurrentSpace
            && f->SLSSpaceGetType && f->SLSCopySpacesForWindows && f->SLSCopyWindowsWithOptionsAndTags
            && f->SLSWindowQueryWindows && f->SLSWindowQueryResultCopyWindows && f->SLSWindowIteratorAdvance
            && f->SLSWindowIteratorGetWindowID && f->SLSWindowIteratorGetParentID && f->SLSWindowIteratorGetTags
            && f->SLSWindowIteratorGetAttributes && f->SLSWindowIteratorGetLevel;
        resolved.windowQuery = resolved.connection && f->SLSWindowQueryWindows && f->SLSWindowQueryResultCopyWindows
            && f->SLSWindowIteratorAdvance && f->SLSWindowIteratorGetWindowID && f->SLSWindowIteratorGetParentID
            && f->SLSWindowIteratorGetTags && f->SLSWindowIteratorGetAttributes && f->SLSWindowIteratorGetLevel
            && f->SLSGetWindowBounds && f->SLSWindowIsOrderedIn && f->SLSGetWindowOwner && f->SLSConnectionGetPID
            && f->SLSCopySpacesForWindows;
        resolved.bridgedMove = rn_async_dispatcher() && rn_move_operation_class();
        resolved.spaceCreate = rn_sync_dispatcher() && rn_create_operation_class();
        resolved.spaceDestroy = rn_destroy_operation_class() != Nil;
        resolved.stages = resolved.spaces && rn_transform_operation_class() && rn_show_operation_class()
            && rn_hide_operation_class() && rn_set_current_operation_class() && rn_set_front_operation_class()
            && f->GetProcessForPID;
        const RNOptionalFunctions *opt = rn_opt_fn();
        resolved.spaceShape = resolved.spaces && rn_set_shape_operation_class()
            && opt->CGSNewRegionWithRect && opt->CGSNewRegionWithRectList && opt->CGSReleaseRegion
            && opt->CGRegionCreateDifferenceWithRegion && opt->CGRegionCreateUnionWithRegion;
        resolved.notifyProcs = f->SLSRegisterNotifyProc && f->SLSRequestNotificationsForWindows;
        resolved.connectionNotifyProcs = f->SLSRegisterConnectionNotifyProc != NULL;
        resolved.focus = f->_SLPSSetFrontProcessWithOptions && f->SLPSPostEventRecordTo && f->_SLPSGetFrontProcess
            && f->GetProcessForPID && f->GetProcessPID;
        resolved.windowAtPoint = resolved.connection && f->SLSFindWindowAndOwner;
        resolved.cornerRadii = f->SLSWindowIteratorGetCornerRadii != NULL;
        resolved.axWindowID = f->_AXUIElementGetWindow != NULL;
        resolved.axRemoteToken = f->_AXUIElementCreateWithRemoteToken && f->_AXUIElementGetWindow;
    });
    RNCapabilities capabilities = resolved;
    capabilities.appKitReady = NSApp != nil;
    return capabilities;
}

size_t rn_missing_symbols(const char *_Nullable *_Nullable names, size_t capacity)
{
    const RNFunctions *f = rn_fn();
    size_t missing = 0;
#define DK_ADD(name)                                                    \
    do {                                                                \
        if (names && missing < capacity) names[missing] = name;         \
        missing++;                                                      \
    } while (0)
#define DK_CHECK(name, ret, params) if (!f->name) DK_ADD(#name);
    DK_PRIVATE_FUNCTIONS(DK_CHECK)
#undef DK_CHECK
    if (!rn_async_dispatcher()) DK_ADD("SLSPerformAsynchronousBridgedWindowManagementOperation");
    if (!rn_sync_dispatcher()) DK_ADD("_SLSPerformSynchronousBridgedWindowManagementOperation");
    if (!rn_move_operation_class()) DK_ADD("SLSBridgedMoveWindowsToManagedSpaceOperation");
    if (!rn_create_operation_class()) DK_ADD("SLSBridgedSpaceCreateOperation");
    if (!rn_destroy_operation_class()) DK_ADD("SLSBridgedSpaceDestroyOperation");
    if (!rn_transform_operation_class()) DK_ADD("SLSBridgedSpaceSetTransformOperation");
    if (!rn_show_operation_class()) DK_ADD("SLSBridgedShowSpacesOperation");
    if (!rn_hide_operation_class()) DK_ADD("SLSBridgedHideSpacesOperation");
    if (!rn_set_current_operation_class()) DK_ADD("SLSBridgedManagedDisplaySetCurrentSpaceOperation");
    if (!rn_set_front_operation_class()) DK_ADD("SLSBridgedSpaceSetFrontPSNOperation");
#undef DK_ADD
    return missing;
}

#pragma mark - Connections

int32_t rn_main_connection(void)
{
    static _Atomic int32_t cached;
    int32_t connection = cached;
    if (connection) return connection;
    const RNFunctions *f = rn_fn();
    if (!f->SLSMainConnectionID) return 0;
    connection = f->SLSMainConnectionID();
    cached = connection;
    return connection;
}

pid_t rn_connection_pid(int32_t connection)
{
    const RNFunctions *f = rn_fn();
    if (!connection || !f->SLSConnectionGetPID) return 0;
    pid_t pid = 0;
    if (f->SLSConnectionGetPID(connection, &pid) != kCGErrorSuccess) return 0;
    return pid > 0 ? pid : 0;  // -1 once the owner is gone
}

bool rn_psn_for_pid(pid_t pid, ProcessSerialNumber *psn)
{
    const RNFunctions *f = rn_fn();
    if (pid <= 0 || !f->GetProcessForPID) return false;
    *psn = (ProcessSerialNumber){0, 0};
    return f->GetProcessForPID(pid, psn) == noErr && (psn->highLongOfPSN || psn->lowLongOfPSN);
}

int32_t rn_connection_for_pid(pid_t pid)
{
    const RNFunctions *f = rn_fn();
    int32_t cid = rn_main_connection();
    ProcessSerialNumber psn;
    if (!cid || !f->SLSGetConnectionIDForPSN || !rn_psn_for_pid(pid, &psn)) return 0;
    int32_t connection = 0;
    if (f->SLSGetConnectionIDForPSN(cid, &psn, &connection) != kCGErrorSuccess) return 0;
    return connection;
}

#pragma mark - Helpers

CFArrayRef rn_create_window_array(const uint32_t *windowIDs, size_t count)
{
    CFNumberRef stack[64];
    CFNumberRef *values = count <= 64 ? stack : malloc(count * sizeof(CFNumberRef));
    if (!values) return NULL;
    for (size_t i = 0; i < count; i++) {
        int32_t wid = (int32_t)windowIDs[i];
        values[i] = CFNumberCreate(kCFAllocatorDefault, kCFNumberSInt32Type, &wid);
        if (!values[i]) {
            for (size_t j = 0; j < i; j++) CFRelease(values[j]);
            if (values != stack) free(values);
            return NULL;
        }
    }
    CFArrayRef array = CFArrayCreate(kCFAllocatorDefault, (const void **)values, (CFIndex)count, &kCFTypeArrayCallBacks);
    for (size_t i = 0; i < count; i++) CFRelease(values[i]);
    if (values != stack) free(values);
    return array;
}

CFArrayRef rn_create_space_array(const uint64_t *spaceIDs, size_t count)
{
    CFNumberRef stack[64];
    CFNumberRef *values = count <= 64 ? stack : malloc(count * sizeof(CFNumberRef));
    if (!values) return NULL;
    for (size_t i = 0; i < count; i++) {
        int64_t sid = (int64_t)spaceIDs[i];
        values[i] = CFNumberCreate(kCFAllocatorDefault, kCFNumberSInt64Type, &sid);
        if (!values[i]) {
            for (size_t j = 0; j < i; j++) CFRelease(values[j]);
            if (values != stack) free(values);
            return NULL;
        }
    }
    CFArrayRef array = CFArrayCreate(kCFAllocatorDefault, (const void **)values, (CFIndex)count, &kCFTypeArrayCallBacks);
    for (size_t i = 0; i < count; i++) CFRelease(values[i]);
    if (values != stack) free(values);
    return array;
}

uint64_t rn_number_u64(CFTypeRef number)
{
    if (!number || CFGetTypeID(number) != CFNumberGetTypeID()) return 0;
    int64_t value = 0;
    CFNumberGetValue((CFNumberRef)number, kCFNumberSInt64Type, &value);
    return (uint64_t)value;
}

double rn_now(void)
{
    static mach_timebase_info_data_t timebase;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        mach_timebase_info(&timebase);
    });
    return (double)mach_absolute_time() * timebase.numer / timebase.denom / 1e9;
}
