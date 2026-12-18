#import "MZMemory.h"
#import "MZLog.h"
#import <mach/mach.h>
#import <mach/vm_region.h>
#import <mach/vm_map.h>
#import <string.h>
#import <stdlib.h>
#import <errno.h>
#import <math.h>
#import <dlfcn.h>
#import <float.h>
#import <mach-o/dyld.h>

typedef kern_return_t (*MZVMRegionFn)(vm_map_t target_task, uint64_t *address, uint64_t *size,
                                     vm_region_flavor_t flavor, vm_region_info_t info,
                                     mach_msg_type_number_t *info_cnt, mach_port_t *object_name);

static MZVMRegionFn gVMRegionFn = NULL;
static BOOL gVMRegionResolved = NO;

static MZVMRegionFn MZVMRegionFunction(void)
{
    if (gVMRegionResolved) return gVMRegionFn;
    gVMRegionResolved = YES;
    const char *names[] = {"mach_vm_region", "vm_region_64", "vm_region"};
    for (size_t i = 0; i < sizeof(names) / sizeof(names[0]); i++) {
        void *sym = dlsym(RTLD_DEFAULT, names[i]);
        if (sym) {
            gVMRegionFn = (MZVMRegionFn)sym;
            break;
        }
    }
    return gVMRegionFn;
}

static const NSUInteger kMZMaxResults = 60000;
static const size_t kMZChunkSize = 4u * 1024u * 1024u;
static const uint64_t kMZMaxRegionSize = 512ull * 1024ull * 1024ull;

static size_t MZSizeForType(MZValueType t)
{
    switch (t) {
        case MZValueTypeI32:
        case MZValueTypeF32:
            return 4;
        default:
            return 8;
    }
}

static BOOL MZParseNumber(NSString *text, MZValueType type, int64_t *outInt, double *outDouble)
{
    if (text.length == 0) return NO;
    NSString *trimmed = [text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (trimmed.length == 0) return NO;
    const char *c = trimmed.UTF8String;
    char *end = NULL;
    if (type == MZValueTypeI32 || type == MZValueTypeI64) {
        errno = 0;
        long long v = strtoll(c, &end, 0);
        if (end == c || *end != '\0' || errno == ERANGE) return NO;
        if (outInt) *outInt = (int64_t)v;
        if (outDouble) *outDouble = (double)v;
        return YES;
    }
    errno = 0;
    double v = strtod(c, &end);
    if (end == c || *end != '\0' || errno == ERANGE) return NO;
    if (isnan(v) || isinf(v)) return NO;
    if (outDouble) *outDouble = v;
    if (outInt) *outInt = (int64_t)v;
    return YES;
}

static BOOL MZMatchBytes(const uint8_t *p, MZValueType type, int64_t iv, double dv)
{
    switch (type) {
        case MZValueTypeI32: {
            int32_t x;
            memcpy(&x, p, 4);
            return x == (int32_t)iv;
        }
        case MZValueTypeI64: {
            int64_t x;
            memcpy(&x, p, 8);
            return x == iv;
        }
        case MZValueTypeF32: {
            float x;
            memcpy(&x, p, 4);
            float f = (float)dv;
            float tol = fmaxf(0.0001f * fabsf(f), 1e-6f);
            return fabsf(x - f) <= tol;
        }
        default: {
            double x;
            memcpy(&x, p, 8);
            double tol = fmax(0.000001 * fabs(dv), 1e-9);
            return fabs(x - dv) <= tol;
        }
    }
}

static NSString *MZFormatValue(const uint8_t *p, MZValueType t)
{
    switch (t) {
        case MZValueTypeI32: {
            int32_t x;
            memcpy(&x, p, 4);
            return [NSString stringWithFormat:@"%d", x];
        }
        case MZValueTypeI64: {
            int64_t x;
            memcpy(&x, p, 8);
            return [NSString stringWithFormat:@"%lld", x];
        }
        case MZValueTypeF32: {
            float x;
            memcpy(&x, p, 4);
            return [NSString stringWithFormat:@"%.5g", x];
        }
        default: {
            double x;
            memcpy(&x, p, 8);
            return [NSString stringWithFormat:@"%.8g", x];
        }
    }
}

static BOOL MZWriteBuffer(uint64_t addr, const void *bytes, size_t len)
{
    kern_return_t kr = vm_write(mach_task_self(), (vm_address_t)addr, (vm_offset_t)(uintptr_t)bytes,
                                (mach_msg_type_number_t)len);
    if (kr == KERN_SUCCESS) return YES;
    vm_address_t page = (vm_address_t)(addr & ~(uint64_t)(vm_page_size - 1));
    vm_size_t psize = (vm_size_t)((addr + len - page) + (vm_page_size - 1)) & ~(vm_page_size - 1);
    if (vm_protect(mach_task_self(), page, psize, false,
                   VM_PROT_READ | VM_PROT_WRITE | VM_PROT_COPY) == KERN_SUCCESS) {
        kr = vm_write(mach_task_self(), (vm_address_t)addr, (vm_offset_t)(uintptr_t)bytes,
                      (mach_msg_type_number_t)len);
    }
    return kr == KERN_SUCCESS;
}

static const NSUInteger kMZMaxSnapshot = 1500000;

static BOOL MZReadValue(uint64_t addr, size_t elem, uint8_t *buf)
{
    vm_size_t got = 0;
    return vm_read_overwrite(mach_task_self(), (vm_address_t)addr, elem, (vm_address_t)buf, &got) == KERN_SUCCESS
        && got == elem;
}

static BOOL MZEncodeValue(NSString *text, MZValueType type, uint8_t *buf, size_t elem)
{
    int64_t iv = 0;
    double dv = 0.0;
    if (!MZParseNumber(text, type, &iv, &dv)) return NO;
    memset(buf, 0, 8);
    switch (type) {
        case MZValueTypeI32: { int32_t v = (int32_t)iv; memcpy(buf, &v, 4); break; }
        case MZValueTypeI64: { int64_t v = iv; memcpy(buf, &v, 8); break; }
        case MZValueTypeF32: { float v = (float)dv; memcpy(buf, &v, 4); break; }
        default: { double v = dv; memcpy(buf, &v, 8); break; }
    }
    (void)elem;
    return YES;
}

static double MZValueNumber(const uint8_t *p, MZValueType type)
{
    switch (type) {
        case MZValueTypeI32: { int32_t x; memcpy(&x, p, 4); return (double)x; }
        case MZValueTypeI64: { int64_t x; memcpy(&x, p, 8); return (double)x; }
        case MZValueTypeF32: { float x; memcpy(&x, p, 4); return (double)x; }
        default: { double x; memcpy(&x, p, 8); return x; }
    }
}

static BOOL MZValuesEqual(const uint8_t *a, const uint8_t *b, MZValueType type)
{
    switch (type) {
        case MZValueTypeI32: case MZValueTypeI64:
            return memcmp(a, b, MZSizeForType(type)) == 0;
        case MZValueTypeF32:
            return fabsf(*(const float *)a - *(const float *)b) <= 1e-6f;
        default:
            return fabs(*(const double *)a - *(const double *)b) <= 1e-9;
    }
}

static uint64_t MZImageBaseContaining(const char *needle)
{
    uint32_t count = _dyld_image_count();
    for (uint32_t i = 0; i < count; i++) {
        const char *name = _dyld_get_image_name(i);
        if (name && needle && strstr(name, needle)) {
            return (uint64_t)(uintptr_t)_dyld_get_image_header(i);
        }
    }
    return 0;
}

static BOOL MZResolveAddressSpec(NSString *spec, uint64_t *outAddr)
{
    NSString *s = [spec stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (s.length == 0) return NO;
    uint64_t base = 0;
    NSString *hexPart = s;
    if ([s hasPrefix:@"N+"] || [s hasPrefix:@"n+"]) {
        base = MZImageBaseContaining("Native.framework");
        hexPart = [s substringFromIndex:2];
    } else if ([s hasPrefix:@"M+"] || [s hasPrefix:@"m+"]) {
        base = (uint64_t)(uintptr_t)_dyld_get_image_header(0);
        hexPart = [s substringFromIndex:2];
    }
    if (base == 0 && ([s hasPrefix:@"N+"] || [s hasPrefix:@"n+"] || [s hasPrefix:@"M+"] || [s hasPrefix:@"m+"])) {
        return NO;
    }
    const char *c = hexPart.UTF8String;
    char *end = NULL;
    errno = 0;
    unsigned long long off = strtoull(c, &end, 0);
    if (end == c || *end != '\0' || errno == ERANGE) return NO;
    *outAddr = base + (uint64_t)off;
    return *outAddr != 0;
}

@implementation MZMemoryScanner {
    NSMutableData *_addresses;
    NSMutableData *_snapAddrs;
    NSMutableData *_snapVals;
    NSMutableArray<NSMutableDictionary *> *_saved;
    NSMutableArray<NSMutableDictionary *> *_frozen;
    dispatch_source_t _freezeTimer;
    MZValueType _type;
}

- (instancetype)init
{
    self = [super init];
    if (self) {
        _addresses = [NSMutableData data];
        _snapAddrs = [NSMutableData data];
        _snapVals = [NSMutableData data];
        _saved = [NSMutableArray array];
        _frozen = [NSMutableArray array];
        _type = MZValueTypeI32;
        [self loadSaved];
    }
    return self;
}

- (MZValueType)type { return _type; }

- (NSUInteger)resultCount { return _addresses.length / sizeof(uint64_t); }

- (NSUInteger)savedCount { return _saved.count; }

- (NSUInteger)frozenCount { return _frozen.count; }

- (void)reset
{
    _addresses = [NSMutableData data];
    _snapAddrs = [NSMutableData data];
    _snapVals = [NSMutableData data];
}

- (NSUInteger)searchInitialText:(NSString *)text type:(MZValueType)type
{
    int64_t iv = 0;
    double dv = 0.0;
    if (!MZParseNumber(text, type, &iv, &dv)) return NSNotFound;

    NSDate *started = [NSDate date];
    _type = type;
    size_t elem = MZSizeForType(type);
    NSMutableData *found = [NSMutableData data];
    uint8_t *buf = (uint8_t *)malloc(kMZChunkSize);
    if (!buf) return 0;
    NSUInteger maxBytes = kMZMaxResults * sizeof(uint64_t);

    MZVMRegionFn regionFn = MZVMRegionFunction();
    if (!regionFn) {
        free(buf);
        MZLog(@"память: в процессе нет vm_region/mach_vm_region — сканирование недоступно");
        return 0;
    }
    uint64_t addr = 0;
    for (;;) {
        uint64_t size = 0;
        vm_region_basic_info_data_64_t info;
        mach_msg_type_number_t count = VM_REGION_BASIC_INFO_COUNT_64;
        mach_port_t object = MACH_PORT_NULL;
        kern_return_t kr = regionFn(mach_task_self(), &addr, &size, VM_REGION_BASIC_INFO_64,
                                    (vm_region_info_t)&info, &count, &object);
        if (kr != KERN_SUCCESS || size == 0) break;

        BOOL rw = (info.protection & (VM_PROT_READ | VM_PROT_WRITE)) == (VM_PROT_READ | VM_PROT_WRITE);
        if (rw && size <= kMZMaxRegionSize) {
            uint64_t a = addr;
            uint64_t end = a + size;
            while (a < end && found.length < maxBytes) {
                uint64_t remain = (end - a) / elem * elem;
                if (remain < elem) break;
                size_t chunk = (size_t)(remain < kMZChunkSize ? remain : kMZChunkSize);
                vm_size_t outSize = 0;
                kern_return_t er = vm_read_overwrite(mach_task_self(), (vm_address_t)a, chunk,
                                                     (vm_address_t)buf, &outSize);
                if (er == KERN_SUCCESS && outSize >= elem) {
                    size_t n = outSize / elem;
                    for (size_t i = 0; i < n; i++) {
                        if (MZMatchBytes(buf + i * elem, type, iv, dv)) {
                            uint64_t hit = a + i * elem;
                            [found appendBytes:&hit length:sizeof(hit)];
                            if (found.length >= maxBytes) break;
                        }
                    }
                }
                a += chunk;
            }
        }
        addr += size;
    }
    free(buf);
    _addresses = found;
    NSTimeInterval took = -[started timeIntervalSinceNow];
    MZLog(@"память: скан %@ → %lu за %.2f с", text, (unsigned long)self.resultCount, took);
    return self.resultCount;
}

- (NSUInteger)refineWithText:(NSString *)text
{
    int64_t iv = 0;
    double dv = 0.0;
    if (!MZParseNumber(text, _type, &iv, &dv)) return NSNotFound;
    size_t elem = MZSizeForType(_type);
    NSUInteger n = _addresses.length / sizeof(uint64_t);
    const uint64_t *addrs = (const uint64_t *)_addresses.bytes;
    NSMutableData *keep = [NSMutableData data];
    uint8_t tmp[8];
    for (NSUInteger i = 0; i < n; i++) {
        vm_size_t got = 0;
        if (vm_read_overwrite(mach_task_self(), (vm_address_t)addrs[i], elem, (vm_address_t)tmp, &got) == KERN_SUCCESS
            && got == elem && MZMatchBytes(tmp, _type, iv, dv)) {
            uint64_t hit = addrs[i];
            [keep appendBytes:&hit length:sizeof(hit)];
        }
    }
    _addresses = keep;
    MZLog(@"память: уточнение %@ → %lu", text, (unsigned long)self.resultCount);
    return self.resultCount;
}

- (NSArray<NSString *> *)resultLinesWithLimit:(NSUInteger)limit
{
    NSUInteger n = self.resultCount;
    NSUInteger m = n < limit ? n : limit;
    const uint64_t *addrs = (const uint64_t *)_addresses.bytes;
    size_t elem = MZSizeForType(_type);
    uint8_t tmp[8];
    NSMutableArray<NSString *> *out = [NSMutableArray arrayWithCapacity:m];
    for (NSUInteger i = 0; i < m; i++) {
        vm_size_t got = 0;
        NSString *val = @"?";
        if (vm_read_overwrite(mach_task_self(), (vm_address_t)addrs[i], elem, (vm_address_t)tmp, &got) == KERN_SUCCESS
            && got == elem) {
            val = MZFormatValue(tmp, _type);
        }
        [out addObject:[NSString stringWithFormat:@"%lu) %#llx = %@", (unsigned long)(i + 1),
                        (unsigned long long)addrs[i], val]];
    }
    return out;
}

- (BOOL)writeText:(NSString *)text toIndex:(NSInteger)index
{
    NSUInteger n = self.resultCount;
    if (index < 1 || (NSUInteger)index > n) return NO;
    int64_t iv = 0;
    double dv = 0.0;
    if (!MZParseNumber(text, _type, &iv, &dv)) return NO;
    uint64_t a = ((const uint64_t *)_addresses.bytes)[index - 1];
    uint8_t tmp[8];
    size_t elem = MZSizeForType(_type);
    switch (_type) {
        case MZValueTypeI32: {
            int32_t v = (int32_t)iv;
            memcpy(tmp, &v, 4);
            break;
        }
        case MZValueTypeI64: {
            int64_t v = iv;
            memcpy(tmp, &v, 8);
            break;
        }
        case MZValueTypeF32: {
            float v = (float)dv;
            memcpy(tmp, &v, 4);
            break;
        }
        default: {
            double v = dv;
            memcpy(tmp, &v, 8);
            break;
        }
    }
    return MZWriteBuffer(a, tmp, elem);
}

- (void)ensureFreezeTimer
{
    if (_freezeTimer) return;
    dispatch_queue_t q = dispatch_get_main_queue();
    _freezeTimer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, q);
    dispatch_source_set_timer(_freezeTimer,
                              dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.12 * NSEC_PER_SEC)),
                              (uint64_t)(0.12 * NSEC_PER_SEC),
                              (uint64_t)(0.02 * NSEC_PER_SEC));
    __weak typeof(self) weakSelf = self;
    dispatch_source_set_event_handler(_freezeTimer, ^{
        MZMemoryScanner *s = weakSelf;
        if (!s) return;
        for (NSDictionary *entry in [s->_frozen copy]) {
            uint64_t a = [entry[@"addr"] unsignedLongLongValue];
            NSData *d = entry[@"data"];
            MZWriteBuffer(a, d.bytes, d.length);
        }
    });
    dispatch_resume(_freezeTimer);
}

- (BOOL)setFrozenAtIndex:(NSInteger)index text:(NSString *)text enabled:(BOOL)enabled
{
    NSUInteger n = self.resultCount;
    if (index < 1 || (NSUInteger)index > n) return NO;
    uint64_t a = ((const uint64_t *)_addresses.bytes)[index - 1];
    for (NSInteger i = (NSInteger)_frozen.count - 1; i >= 0; i--) {
        if ([_frozen[(NSUInteger)i][@"addr"] unsignedLongLongValue] == a) [_frozen removeObjectAtIndex:(NSUInteger)i];
    }
    if (!enabled) return YES;

    size_t elem = MZSizeForType(_type);
    uint8_t tmp[8];
    NSString *trimmed = [text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (trimmed.length == 0) {
        vm_size_t got = 0;
        if (vm_read_overwrite(mach_task_self(), (vm_address_t)a, elem, (vm_address_t)tmp, &got) != KERN_SUCCESS
            || got != elem) {
            return NO;
        }
    } else {
        int64_t iv = 0;
        double dv = 0.0;
        if (!MZParseNumber(trimmed, _type, &iv, &dv)) return NO;
        if (_type == MZValueTypeI32) {
            int32_t v = (int32_t)iv;
            memcpy(tmp, &v, 4);
        } else if (_type == MZValueTypeI64) {
            int64_t v = iv;
            memcpy(tmp, &v, 8);
        } else if (_type == MZValueTypeF32) {
            float v = (float)dv;
            memcpy(tmp, &v, 4);
        } else {
            double v = dv;
            memcpy(tmp, &v, 8);
        }
    }
    NSMutableDictionary *entry = [NSMutableDictionary dictionary];
    entry[@"addr"] = @(a);
    entry[@"data"] = [NSData dataWithBytes:tmp length:elem];
    [_frozen addObject:entry];
    [self ensureFreezeTimer];
    return YES;
}

- (BOOL)unfreezeAll
{
    [_frozen removeAllObjects];
    return YES;
}

#pragma mark - Unknown-value search

- (NSUInteger)snapshotMinText:(NSString *)minText maxText:(NSString *)maxText type:(MZValueType)type
{
    double lo = -DBL_MAX, hi = DBL_MAX;
    NSString *mn = [minText stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    NSString *mx = [maxText stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (mn.length) {
        int64_t iv = 0; double dv = 0;
        if (type == MZValueTypeI32 || type == MZValueTypeI64) {
            if (!MZParseNumber(mn, type, &iv, &dv)) return NSNotFound;
            lo = (double)iv;
        } else {
            if (!MZParseNumber(mn, type, &iv, &dv)) return NSNotFound;
            lo = dv;
        }
    }
    if (mx.length) {
        int64_t iv = 0; double dv = 0;
        if (type == MZValueTypeI32 || type == MZValueTypeI64) {
            if (!MZParseNumber(mx, type, &iv, &dv)) return NSNotFound;
            hi = (double)iv;
        } else {
            if (!MZParseNumber(mx, type, &iv, &dv)) return NSNotFound;
            hi = dv;
        }
    }
    if (lo > hi) return NSNotFound;

    NSDate *started = [NSDate date];
    _type = type;
    size_t elem = MZSizeForType(type);
    NSMutableData *snapA = [NSMutableData data];
    NSMutableData *snapV = [NSMutableData data];
    uint8_t *buf = (uint8_t *)malloc(kMZChunkSize);
    if (!buf) return 0;

    MZVMRegionFn regionFn = MZVMRegionFunction();
    if (!regionFn) {
        free(buf);
        return 0;
    }
    uint64_t addr = 0;
    BOOL hitCap = NO;
    for (;;) {
        uint64_t size = 0;
        vm_region_basic_info_data_64_t info;
        mach_msg_type_number_t count = VM_REGION_BASIC_INFO_COUNT_64;
        mach_port_t object = MACH_PORT_NULL;
        kern_return_t kr = regionFn(mach_task_self(), &addr, &size, VM_REGION_BASIC_INFO_64,
                                    (vm_region_info_t)&info, &count, &object);
        if (kr != KERN_SUCCESS || size == 0) break;
        BOOL rw = (info.protection & (VM_PROT_READ | VM_PROT_WRITE)) == (VM_PROT_READ | VM_PROT_WRITE);
        if (rw && size <= kMZMaxRegionSize) {
            uint64_t a = addr;
            uint64_t end = a + size;
            while (a < end && !hitCap) {
                uint64_t remain = (end - a) / elem * elem;
                if (remain < elem) break;
                size_t chunk = (size_t)(remain < kMZChunkSize ? remain : kMZChunkSize);
                vm_size_t outSize = 0;
                if (vm_read_overwrite(mach_task_self(), (vm_address_t)a, chunk,
                                      (vm_address_t)buf, &outSize) == KERN_SUCCESS && outSize >= elem) {
                    size_t n = outSize / elem;
                    for (size_t i = 0; i < n; i++) {
                        const uint8_t *p = buf + i * elem;
                        double v = MZValueNumber(p, type);
                        if (isnan(v) || isinf(v)) continue;
                        if (v < lo || v > hi) continue;
                        uint64_t hit = a + i * elem;
                        [snapA appendBytes:&hit length:sizeof(hit)];
                        [snapV appendBytes:p length:elem];
                        if (snapA.length / sizeof(uint64_t) >= kMZMaxSnapshot) { hitCap = YES; break; }
                    }
                }
                a += chunk;
            }
        }
        addr += size;
    }
    free(buf);
    _snapAddrs = snapA;
    _snapVals = snapV;
    _addresses = [snapA mutableCopy];
    NSTimeInterval took = -[started timeIntervalSinceNow];
    MZLog(@"память: снимок %@..%@ (%@) → %lu за %.2f с%@", mn.length ? mn : @"-∞", mx.length ? mx : @"+∞",
          type == MZValueTypeI64 ? @"I64" : (type == MZValueTypeF32 ? @"F32" : (type == MZValueTypeF64 ? @"F64" : @"I32")),
          (unsigned long)self.resultCount, took, hitCap ? @" (лимит)" : @"");
    return self.resultCount;
}

- (NSUInteger)filterSnapshotMode:(MZDiffMode)mode text:(NSString *)text
{
    size_t elem = MZSizeForType(_type);
    NSUInteger n = _snapAddrs.length / sizeof(uint64_t);
    if (n == 0) return 0;
    int64_t eiv = 0; double edv = 0.0;
    if (mode == MZDiffModeEqual) {
        if (!MZParseNumber(text, _type, &eiv, &edv)) return NSNotFound;
    }
    const uint64_t *addrs = (const uint64_t *)_snapAddrs.bytes;
    const uint8_t *vals = (const uint8_t *)_snapVals.bytes;
    NSMutableData *keepA = [NSMutableData data];
    NSMutableData *keepV = [NSMutableData data];
    uint8_t cur[8];
    for (NSUInteger i = 0; i < n; i++) {
        if (!MZReadValue(addrs[i], elem, cur)) continue;
        const uint8_t *old = vals + i * elem;
        double ov = MZValueNumber(old, _type);
        double cv = MZValueNumber(cur, _type);
        BOOL match = NO;
        switch (mode) {
            case MZDiffModeChanged: match = !MZValuesEqual(old, cur, _type); break;
            case MZDiffModeUnchanged: match = MZValuesEqual(old, cur, _type); break;
            case MZDiffModeIncreased: match = cv > ov; break;
            case MZDiffModeDecreased: match = cv < ov; break;
            default: match = MZMatchBytes(cur, _type, eiv, edv); break;
        }
        if (match) {
            uint64_t hit = addrs[i];
            [keepA appendBytes:&hit length:sizeof(hit)];
            [keepV appendBytes:cur length:elem];
        }
    }
    _snapAddrs = keepA;
    _snapVals = keepV;
    _addresses = [keepA mutableCopy];
    const char *names[] = {"изменилось", "не изменилось", "увеличилось", "уменьшилось", "равно"};
    MZLog(@"память: фильтр «%s» → %lu", names[mode >= 0 && mode <= 4 ? mode : 0], (unsigned long)self.resultCount);
    return self.resultCount;
}

#pragma mark - Batch write / freeze

- (NSUInteger)writeTextToAll:(NSString *)text
{
    size_t elem = MZSizeForType(_type);
    uint8_t buf[8];
    if (!MZEncodeValue(text, _type, buf, elem)) return 0;
    NSUInteger n = self.resultCount;
    NSUInteger lim = n < 5000 ? n : 5000;
    const uint64_t *addrs = (const uint64_t *)_addresses.bytes;
    NSUInteger ok = 0;
    for (NSUInteger i = 0; i < lim; i++) {
        if (MZWriteBuffer(addrs[i], buf, elem)) ok++;
    }
    MZLog(@"память: записать всем (%@) → %lu/%lu", text, (unsigned long)ok, (unsigned long)lim);
    return ok;
}

- (void)addFrozenAddr:(uint64_t)a data:(NSData *)d
{
    for (NSInteger i = (NSInteger)_frozen.count - 1; i >= 0; i--) {
        if ([_frozen[(NSUInteger)i][@"addr"] unsignedLongLongValue] == a) [_frozen removeObjectAtIndex:(NSUInteger)i];
    }
    NSMutableDictionary *entry = [NSMutableDictionary dictionary];
    entry[@"addr"] = @(a);
    entry[@"data"] = d;
    [_frozen addObject:entry];
    [self ensureFreezeTimer];
}

- (NSUInteger)freezeAllWithText:(NSString *)text
{
    size_t elem = MZSizeForType(_type);
    NSString *trimmed = [text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    uint8_t fixed[8];
    BOOL useFixed = NO;
    if (trimmed.length) {
        if (!MZEncodeValue(trimmed, _type, fixed, elem)) return 0;
        useFixed = YES;
    }
    NSUInteger n = self.resultCount;
    NSUInteger lim = n < 2000 ? n : 2000;
    const uint64_t *addrs = (const uint64_t *)_addresses.bytes;
    NSUInteger ok = 0;
    for (NSUInteger i = 0; i < lim; i++) {
        uint8_t tmp[8];
        if (useFixed) {
            memcpy(tmp, fixed, elem);
        } else if (!MZReadValue(addrs[i], elem, tmp)) {
            continue;
        }
        [self addFrozenAddr:addrs[i] data:[NSData dataWithBytes:tmp length:elem]];
        ok++;
    }
    MZLog(@"память: заморозить все → %lu", (unsigned long)ok);
    return ok;
}

#pragma mark - Saved addresses

- (void)loadSaved
{
    NSArray *arr = [[NSUserDefaults standardUserDefaults] arrayForKey:@"mz.saved"];
    for (NSDictionary *d in arr) {
        if (![d isKindOfClass:NSDictionary.class]) continue;
        NSString *spec = d[@"spec"];
        NSString *name = d[@"name"] ?: @"";
        NSInteger t = [d[@"type"] integerValue];
        uint64_t a = 0;
        if (spec && MZResolveAddressSpec(spec, &a)) {
            NSMutableDictionary *e = [NSMutableDictionary dictionary];
            e[@"addr"] = @(a);
            e[@"type"] = @(t);
            e[@"name"] = name;
            e[@"spec"] = spec;
            [_saved addObject:e];
        }
    }
}

- (void)persistSaved
{
    NSMutableArray *arr = [NSMutableArray array];
    for (NSDictionary *e in _saved) {
        [arr addObject:@{@"spec": e[@"spec"] ?: @"", @"name": e[@"name"] ?: @"", @"type": e[@"type"] ?: @0}];
    }
    [[NSUserDefaults standardUserDefaults] setObject:arr forKey:@"mz.saved"];
}

- (BOOL)addSavedSpec:(NSString *)spec name:(NSString *)name type:(MZValueType)type
{
    uint64_t a = 0;
    if (!MZResolveAddressSpec(spec, &a)) return NO;
    NSMutableDictionary *e = [NSMutableDictionary dictionary];
    e[@"addr"] = @(a);
    e[@"type"] = @(type);
    e[@"name"] = name.length ? name : @"—";
    e[@"spec"] = [spec stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    [_saved addObject:e];
    [self persistSaved];
    MZLog(@"память: сохранён адрес %@ (%@) = %#llx", e[@"name"], e[@"spec"], (unsigned long long)a);
    return YES;
}

- (NSArray<NSString *> *)savedLinesWithLimit:(NSUInteger)limit
{
    NSUInteger n = _saved.count;
    NSUInteger m = n < limit ? n : limit;
    NSMutableArray<NSString *> *out = [NSMutableArray arrayWithCapacity:m];
    for (NSUInteger i = 0; i < m; i++) {
        NSDictionary *e = _saved[i];
        uint64_t a = [e[@"addr"] unsignedLongLongValue];
        MZValueType t = (MZValueType)[e[@"type"] integerValue];
        size_t elem = MZSizeForType(t);
        uint8_t tmp[8];
        NSString *val = @"?";
        if (MZReadValue(a, elem, tmp)) val = MZFormatValue(tmp, t);
        static const char *tn[] = {"I32", "F32", "I64", "F64"};
        [out addObject:[NSString stringWithFormat:@"%lu) %@ [%s] %#llx = %@", (unsigned long)(i + 1),
                        e[@"name"], tn[t >= 0 && t <= 3 ? t : 0], (unsigned long long)a, val]];
    }
    return out;
}

- (BOOL)writeText:(NSString *)text toSavedIndex:(NSInteger)idx
{
    if (idx < 1 || (NSUInteger)idx > _saved.count) return NO;
    NSDictionary *e = _saved[(NSUInteger)(idx - 1)];
    MZValueType t = (MZValueType)[e[@"type"] integerValue];
    size_t elem = MZSizeForType(t);
    uint8_t buf[8];
    if (!MZEncodeValue(text, t, buf, elem)) return NO;
    return MZWriteBuffer([e[@"addr"] unsignedLongLongValue], buf, elem);
}

- (BOOL)freezeSavedIndex:(NSInteger)idx text:(NSString *)text enabled:(BOOL)enabled
{
    if (idx < 1 || (NSUInteger)idx > _saved.count) return NO;
    NSDictionary *e = _saved[(NSUInteger)(idx - 1)];
    uint64_t a = [e[@"addr"] unsignedLongLongValue];
    if (!enabled) {
        for (NSInteger i = (NSInteger)_frozen.count - 1; i >= 0; i--) {
            if ([_frozen[(NSUInteger)i][@"addr"] unsignedLongLongValue] == a) [_frozen removeObjectAtIndex:(NSUInteger)i];
        }
        return YES;
    }
    MZValueType t = (MZValueType)[e[@"type"] integerValue];
    size_t elem = MZSizeForType(t);
    uint8_t tmp[8];
    NSString *trimmed = [text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (trimmed.length == 0) {
        if (!MZReadValue(a, elem, tmp)) return NO;
    } else if (!MZEncodeValue(trimmed, t, tmp, elem)) {
        return NO;
    }
    [self addFrozenAddr:a data:[NSData dataWithBytes:tmp length:elem]];
    return YES;
}

- (BOOL)removeSavedIndex:(NSInteger)idx
{
    if (idx < 1 || (NSUInteger)idx > _saved.count) return NO;
    [_saved removeObjectAtIndex:(NSUInteger)(idx - 1)];
    [self persistSaved];
    return YES;
}

@end