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

@implementation MZMemoryScanner {
    NSMutableData *_addresses;
    NSMutableArray<NSMutableDictionary *> *_frozen;
    dispatch_source_t _freezeTimer;
    MZValueType _type;
}

- (instancetype)init
{
    self = [super init];
    if (self) {
        _addresses = [NSMutableData data];
        _frozen = [NSMutableArray array];
        _type = MZValueTypeI32;
    }
    return self;
}

- (MZValueType)type { return _type; }

- (NSUInteger)resultCount { return _addresses.length / sizeof(uint64_t); }

- (NSUInteger)frozenCount { return _frozen.count; }

- (void)reset
{
    _addresses = [NSMutableData data];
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

@end