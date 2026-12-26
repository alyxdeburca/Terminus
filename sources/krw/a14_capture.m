#import "a14_capture.h"

#import <dlfcn.h>
#import <objc/message.h>
#import <string.h>
#import <sys/sysctl.h>
#import <IOKit/IOKitLib.h>

// This mirrors the seed at tools/model_building/h18_zero_seed.mil: a 27-op
// fp16 add chain. The graph size is not arbitrary. The vulnerable plane
// machinery only exists in a procedure graph of that shape, so a smaller seed
// compiles cleanly and produces an artifact with none of the structure the
// carrier needs. Changing this string means changing the seed on disk too.
static NSString *const KRWA14CaptureSeedMIL =
    @"program(1.3)\n"
    @"[buildInfo = dict<string, string>({})]\n"
    @"{\n"
    @"  func main<ios18>(\n"
    @"      tensor<fp16, [1, 1, 1, 1]> t0,\n"
    @"      tensor<fp16, [1, 1, 1, 1]> m00,\n"
    @"      tensor<fp16, [1, 1, 1, 1]> m01,\n"
    @"      tensor<fp16, [1, 1, 1, 1]> a00,\n"
    @"      tensor<fp16, [1, 1, 1, 1]> a01,\n"
    @"      tensor<fp16, [1, 1, 1, 1]> a02,\n"
    @"      tensor<fp16, [1, 1, 1, 1]> a03,\n"
    @"      tensor<fp16, [1, 1, 1, 1]> a04,\n"
    @"      tensor<fp16, [1, 1, 1, 1]> a05,\n"
    @"      tensor<fp16, [1, 1, 1, 1]> a06,\n"
    @"      tensor<fp16, [1, 1, 1, 1]> a07) {\n"
    @"    tensor<fp16, [1, 1, 1, 1]> s00 = add(x = t0, y = m00)[name = string(\"s00\")];\n"
    @"    tensor<fp16, [1, 1, 1, 1]> s01 = add(x = s00, y = m01)[name = string(\"s01\")];\n"
    @"    tensor<fp16, [1, 1, 1, 1]> s02 = add(x = s01, y = a00)[name = string(\"s02\")];\n"
    @"    tensor<fp16, [1, 1, 1, 1]> s03 = add(x = s02, y = a01)[name = string(\"s03\")];\n"
    @"    tensor<fp16, [1, 1, 1, 1]> s04 = add(x = s03, y = a02)[name = string(\"s04\")];\n"
    @"    tensor<fp16, [1, 1, 1, 1]> s05 = add(x = s04, y = a03)[name = string(\"s05\")];\n"
    @"    tensor<fp16, [1, 1, 1, 1]> s06 = add(x = s05, y = a04)[name = string(\"s06\")];\n"
    @"    tensor<fp16, [1, 1, 1, 1]> s07 = add(x = s06, y = a05)[name = string(\"s07\")];\n"
    @"    tensor<fp16, [1, 1, 1, 1]> s08 = add(x = s07, y = a06)[name = string(\"s08\")];\n"
    @"    tensor<fp16, [1, 1, 1, 1]> t1 = add(x = s08, y = a07)[name = string(\"t1\")];\n"
    @"  } -> (t1);\n"
    @"}\n";

static NSString *const KRWA14CaptureErrorDomain =
    @"com.0xjohnny.krw.a14-capture";

static NSError *CaptureError(NSInteger code, NSString *message) {
    return [NSError errorWithDomain:KRWA14CaptureErrorDomain
                               code:code
                           userInfo:@{NSLocalizedDescriptionKey : message}];
}

static NSString *CaptureSysctl(const char *name) {
    size_t size = 0;
    if (sysctlbyname(name, NULL, &size, NULL, 0) != 0 || size < 2) return nil;
    NSMutableData *data = [NSMutableData dataWithLength:size];
    if (sysctlbyname(name, data.mutableBytes, &size, NULL, 0) != 0) return nil;
    return [NSString stringWithUTF8String:data.bytes];
}

// _ANEModel keeps the compiler's attribution dictionary here; the value is a
// modelAttributes map whose CompiledInputSourceFileName is the produced file.
static id CaptureSafeValue(id object, NSString *key) {
    if (!object) return nil;
    @try {
        return [object valueForKey:key];
    } @catch (__unused NSException *exception) {
        return nil;
    }
}

static NSString *CapturePathFromObject(id object) {
    if ([object isKindOfClass:NSURL.class]) return [(NSURL *)object path];
    if ([object isKindOfClass:NSString.class]) return object;
    return nil;
}

NSString *KRWA14CaptureArchitectureForDevice(void) {
    NSString *machine = CaptureSysctl("hw.machine");
    // A14 is iPhone13,1 (D52gAP). h13g is the token its own H11 driver
    // advertises (kernelcache 24B156 AppleH11ANEInterface string table).
    if ([machine isEqualToString:@"iPhone13,1"]) return @"h13g";
    return nil;
}

// Walk the compiler's output directory for HWX artifacts. The service names
// the produced carrier itself and the name is not contractual, so enumerate
// rather than assume.
static NSArray<NSURL *> *CaptureHWXCandidates(NSURL *directory) {
    NSFileManager *fileManager = NSFileManager.defaultManager;
    NSURL *root = directory;
    // The compile directory may nest one level; climb until a directory that
    // actually contains .hwx files is found, bounded so a bad path cannot spin.
    for (NSUInteger depth = 0; depth < 4 && root; ++depth) {
        NSMutableArray<NSURL *> *found = [NSMutableArray array];
        NSDirectoryEnumerator<NSURL *> *walker =
            [fileManager enumeratorAtURL:root
              includingPropertiesForKeys:nil
                                 options:NSDirectoryEnumerationSkipsHiddenFiles
                            errorHandler:nil];
        for (NSURL *item in walker) {
            if ([item.pathExtension caseInsensitiveCompare:@"hwx"] ==
                NSOrderedSame) {
                [found addObject:item];
            }
        }
        if (found.count > 0) return found;
        root = root.URLByDeletingLastPathComponent;
        // Do not climb into the user's home or above.
        if ([root.path isEqualToString:@"/"] ||
            [root.path isEqualToString:NSHomeDirectory()]) {
            break;
        }
    }
    return @[];
}

BOOL KRWA14CaptureNativeCarrier(NSString *targetArchitecture,
                                KRWA14CaptureLog logger,
                                NSError **error) {
    void (^log)(NSString *) = ^(NSString *line) {
        if (logger) logger(line);
    };
    NSString *architecture =
        targetArchitecture.length ? targetArchitecture :
                                    KRWA14CaptureArchitectureForDevice();
    if (architecture.length == 0) {
        if (error) {
            *error = CaptureError(1, @"no A14 architecture token for this device");
        }
        return NO;
    }

    void *framework = dlopen(
        "/System/Library/PrivateFrameworks/AppleNeuralEngine.framework/"
        "AppleNeuralEngine",
        RTLD_NOW | RTLD_LOCAL);
    if (!framework) {
        if (error) {
            *error = CaptureError(2, @"AppleNeuralEngine framework unavailable");
        }
        return NO;
    }

    Class clientClass = NSClassFromString(@"_ANEClient");
    Class qosClass = NSClassFromString(@"_ANEQoSMapper");
    Class modelClass = NSClassFromString(@"_ANEModel");
    SEL qosSelector = NSSelectorFromString(@"aneDefaultTaskQoS");
    SEL sharedSelector = NSSelectorFromString(@"sharedConnection");
    SEL modelSelector = NSSelectorFromString(@"modelAtURL:key:mpsConstants:");
    SEL compileSelector = NSSelectorFromString(@"compileModel:options:qos:error:");
    if (!clientClass || !qosClass || !modelClass ||
        ![(id)clientClass respondsToSelector:sharedSelector] ||
        ![(id)qosClass respondsToSelector:qosSelector] ||
        ![(id)modelClass respondsToSelector:modelSelector] ||
        ![(id)clientClass respondsToSelector:compileSelector]) {
        if (error) {
            *error = CaptureError(3, @"private ANE selectors unavailable");
        }
        return NO;
    }

    unsigned int qos = ((unsigned int (*)(id, SEL))objc_msgSend)(
        (id)qosClass, qosSelector);
    id client = ((id (*)(id, SEL))objc_msgSend)((id)clientClass,
                                                sharedSelector);
    if (!client) {
        if (error) *error = CaptureError(4, @"ANE shared connection unavailable");
        return NO;
    }
    log([NSString stringWithFormat:@"A14_CAPTURE BEGIN arch=%@ qos=%u",
                                   architecture, qos]);

    NSFileManager *fileManager = NSFileManager.defaultManager;
    NSURL *support = [[fileManager URLsForDirectory:NSApplicationSupportDirectory
                                         inDomains:NSUserDomainMask] firstObject];
    // The compile service expects this directory to exist before the package
    // files are written into it.
    NSURL *packageURL = [support URLByAppendingPathComponent:
                             [NSString stringWithFormat:
                                 @"a14-capture-%@.anepackage",
                                 NSUUID.UUID.UUIDString]
                                               isDirectory:YES];
    NSError *setupError = nil;
    if (![fileManager createDirectoryAtURL:packageURL
               withIntermediateDirectories:NO
                                attributes:nil
                                     error:&setupError]) {
        if (error) {
            *error = setupError ?: CaptureError(5, @"failed to create capture package");
        }
        return NO;
    }

    NSDictionary *architectureOptions = @{
        @"TargetArchitecture" : architecture,
        @"UseExtendedMachoFormat" : @YES,
    };
    NSDictionary *compilerPlist = @{
        @"all" : architectureOptions,
        architecture : architectureOptions,
    };
    NSData *compilerData = [NSPropertyListSerialization
        dataWithPropertyList:compilerPlist
                      format:NSPropertyListXMLFormat_v1_0
                     options:0
                       error:&setupError];
    NSURL *compilerURL = [packageURL
        URLByAppendingPathComponent:@"compiler_options.plist"];
    NSURL *mlirURL = [packageURL
        URLByAppendingPathComponent:@"main_ANE_region_0_0.bc.mlir"];
    BOOL wrote = compilerData &&
        [compilerData writeToURL:compilerURL
                         options:NSDataWritingAtomic
                           error:&setupError] &&
        [[KRWA14CaptureSeedMIL dataUsingEncoding:NSUTF8StringEncoding]
            writeToURL:mlirURL options:NSDataWritingAtomic error:&setupError];
    if (!wrote) {
        [fileManager removeItemAtURL:packageURL error:nil];
        if (error) {
            *error = setupError ?: CaptureError(5, @"failed to write capture package");
        }
        return NO;
    }

    NSString *key = [NSString stringWithFormat:@"a14-capture-%@",
                                               NSUUID.UUID.UUIDString];
    id model = ((id (*)(id, SEL, id, id, id))objc_msgSend)(
        (id)modelClass, modelSelector, packageURL, key, @"a14-capture-constants");
    if (!model) {
        [fileManager removeItemAtURL:packageURL error:nil];
        if (error) *error = CaptureError(6, @"failed to construct capture model");
        return NO;
    }

    NSDictionary *compileOptions = @{
        @"kANEFModelType" : @"kANEFModelANECIR",
        @"kANEFCompilerOptionsFilenameKey" : @"compiler_options.plist",
        @"kANEFNetPlistFilenameKey" : @"main_ANE_region_0_0.bc.mlir",
        @"kANEFTargetArchitectureKey" : architecture,
        @"kANEFRetainModelsWithoutSourceURLKey" : @YES,
    };
    NSError *compileError = nil;
    BOOL compiled = ((BOOL (*)(id, SEL, id, NSDictionary *, unsigned int,
                               NSError **))objc_msgSend)(
        client, compileSelector, model, compileOptions, qos, &compileError);
    NSDictionary *attributes = CaptureSafeValue(model, @"modelAttributes");
    NSString *compiledPath = CapturePathFromObject(
        attributes[@"CompiledInputSourceFileName"]);
    log([NSString stringWithFormat:
        @"A14_CAPTURE COMPILE ok=%d path=%@ error=%@",
        compiled, compiledPath ?: @"<nil>",
        compileError.localizedDescription ?: @"none"]);

    NSArray<NSURL *> *candidates = @[];
    if (compiledPath.length > 0) {
        candidates = CaptureHWXCandidates(
            [NSURL fileURLWithPath:compiledPath].URLByDeletingLastPathComponent);
    }
    if (candidates.count == 0) {
        [fileManager removeItemAtURL:packageURL error:nil];
        if (error) {
            *error = compileError ?: CaptureError(
                7, @"compiler produced no HWX artifact");
        }
        return NO;
    }

    NSURL *documents = [[fileManager URLsForDirectory:NSDocumentDirectory
                                            inDomains:NSUserDomainMask]
        firstObject];
    BOOL anyWritten = NO;
    for (NSURL *candidate in candidates) {
        NSData *bytes = [NSData dataWithContentsOfURL:candidate];
        if (bytes.length == 0) continue;
        // Keep the compiler's own name so the artifact's provenance is
        // traceable, but prefix it so a capture is never mistaken for one of
        // the pinned carriers in resources/.
        NSString *name = [@"a14-capture-" stringByAppendingString:
                                      candidate.lastPathComponent];
        NSURL *destination = [documents URLByAppendingPathComponent:name];
        NSError *writeError = nil;
        if ([bytes writeToURL:destination options:NSDataWritingAtomic
                        error:&writeError]) {
            anyWritten = YES;
            log([NSString stringWithFormat:
                @"A14_CAPTURE WROTE %@ bytes=%lu", destination.path,
                (unsigned long)bytes.length]);
        } else {
            log([NSString stringWithFormat:
                @"A14_CAPTURE WRITE_FAILED %@ error=%@", destination.path,
                writeError.localizedDescription ?: @"unknown"]);
        }
    }
    [fileManager removeItemAtURL:packageURL error:nil];
    if (!anyWritten && error) {
        *error = CaptureError(8, @"no artifact could be written to Documents");
    }
    log([NSString stringWithFormat:@"A14_CAPTURE END wrote=%d count=%lu",
                                   anyWritten,
                                   (unsigned long)candidates.count]);
    return anyWritten;
}

#pragma mark - ANE device properties

// Property keys the 24B156 kernel publishes on the ANE IOService node.
// Verified present in the decompressed exact kernelcache:
//   ANEDevicePropertyTypeANEArchitectureTypeStr  (the arch token, as a string)
//   ANEDevicePropertyANECPUSubType               (the HWX subtype word)
//   ANEDevicePropertyANEHWBoardType
//   ANEDevicePropertyANEHWBoardSubType
//   ANEDevicePropertyANEVersion / ANEMinorVersion
static NSArray<NSString *> *CaptureANEDevicePropertyKeys(void) {
    return @[
        @"ANEDevicePropertyTypeANEArchitectureTypeStr",
        @"ANEDevicePropertyANECPUSubType",
        @"ANEDevicePropertyANEHWBoardType",
        @"ANEDevicePropertyANEHWBoardSubType",
        @"ANEDevicePropertyANEVersion",
        @"ANEDevicePropertyANEMinorVersion",
        @"ANEDevicePropertyNumANEs",
        @"ANEDevicePropertyNumANECores",
    ];
}

static NSString *CaptureDescribeProperty(id value) {
    if (!value) return @"<absent>";
    if ([value isKindOfClass:NSString.class]) return value;
    if ([value isKindOfClass:NSNumber.class]) {
        NSNumber *number = (NSNumber *)value;
        const char *type = number.objCType;
        // Print the integer value *and* the raw bits: the architecture fields
        // are read as 32-bit words by the HWX header, so a decimal that
        // happens to look right is not enough.
        if (type && (strcmp(type, "i") == 0 || strcmp(type, "I") == 0 ||
                     strcmp(type, "q") == 0 || strcmp(type, "Q") == 0 ||
                     strcmp(type, "l") == 0 || strcmp(type, "L") == 0)) {
            unsigned long long v = number.unsignedLongLongValue;
            return [NSString stringWithFormat:@"%llu (0x%llx)", v, v];
        }
        return number.description;
    }
    if ([value isKindOfClass:NSData.class]) {
        return [NSString stringWithFormat:@"data<%@>", value];
    }
    return [NSString stringWithFormat:@"<%@: %@>",
                     NSStringFromClass([value class]), value];
}

BOOL KRWA14LogDeviceArchitecture(KRWA14CaptureLog logger, NSError **error) {
    KRWA14CaptureLog log = logger ?: ^(NSString *line) { (void)line; };
    NSString *machine = CaptureSysctl("hw.machine");
    NSString *build = CaptureSysctl("kern.osversion");
    log([NSString stringWithFormat:@"A14_PROP BEGIN machine=%@ build=%@",
                                   machine ?: @"<nil>", build ?: @"<nil>"]);

    // The ANE device node is /arm-io/ane0 on this platform (verified in the
    // 24B156 kernelcache: "/arm-io/ane0", "ANE0", "AppleGenericANEHAL"). Match
    // it by path rather than by driver class name, which differs per SoC.
    io_registry_entry_t node = IORegistryEntryFromPath(
        kIOMainPortDefault, kIOServicePlane ":/arm-io/ane0");
    if (node != IO_OBJECT_NULL) {
        io_name_t name = {0};
        IORegistryEntryGetName(node, name);
        log([NSString stringWithFormat:@"A14_PROP node=/arm-io/ane0 (%s)", name]);
    } else {
        log(@"A14_PROP /arm-io/ane0 not found; scanning IOService plane");
        CFMutableDictionaryRef match = IOServiceMatching("IOPlatformDevice");
        io_iterator_t it = IO_OBJECT_NULL;
        if (match && IOServiceGetMatchingServices(kIOMainPortDefault, match,
                                                  &it) == KERN_SUCCESS) {
            io_object_t svc;
            while ((svc = IOIteratorNext(it)) != IO_OBJECT_NULL) {
                io_name_t name = {0};
                IORegistryEntryGetName(svc, name);
                if (strncmp(name, "ane", 3) == 0) {
                    log([NSString stringWithFormat:
                        @"A14_PROP   candidate %s", name]);
                    if (node == IO_OBJECT_NULL) {
                        // Take our own reference: the loop releases `svc`
                        // below, and using that reference afterwards would be
                        // a use-after-release.
                        node = svc;
                        IOObjectRetain(node);
                    }
                }
                IOObjectRelease(svc);
            }
            IOObjectRelease(it);
        }
    }

    if (node == IO_OBJECT_NULL) {
        log(@"A14_PROP no ANE node found");
        if (error) *error = CaptureError(21, @"ANE service node not found");
        return NO;
    }

    NSArray<NSString *> *keys = CaptureANEDevicePropertyKeys();
    BOOL any = NO;
    for (NSString *key in keys) {
        CFTypeRef value = IORegistryEntryCreateCFProperty(
            node, (__bridge CFStringRef)key, kCFAllocatorDefault, 0);
        id object = (__bridge_transfer id)value;
        if (object) any = YES;
        log([NSString stringWithFormat:@"A14_PROP   %@ = %@", key,
            CaptureDescribeProperty(object)]);
    }

    // The properties may also live on the parent (the platform device). Walk
    // up a couple of levels so a layout difference between SoCs cannot hide
    // the value.
    io_registry_entry_t parent = IO_OBJECT_NULL;
    if (IORegistryEntryGetParentEntry(node, kIOServicePlane, &parent)
            == KERN_SUCCESS && parent != IO_OBJECT_NULL) {
        io_name_t pname = {0};
        IORegistryEntryGetName(parent, pname);
        log([NSString stringWithFormat:@"A14_PROP parent=%s", pname]);
        for (NSString *key in keys) {
            CFTypeRef value = IORegistryEntryCreateCFProperty(
                parent, (__bridge CFStringRef)key, kCFAllocatorDefault, 0);
            id object = (__bridge_transfer id)value;
            if (object) {
                log([NSString stringWithFormat:@"A14_PROP   parent.%@ = %@",
                    key, CaptureDescribeProperty(object)]);
                any = YES;
            }
        }
        IOObjectRelease(parent);
    }
    IOObjectRelease(node);
    log([NSString stringWithFormat:@"A14_PROP END any=%d", any]);
    if (!any && error) {
        *error = CaptureError(22, @"no ANE device properties readable");
    }
    return any;
}
