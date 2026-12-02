#import <Foundation/Foundation.h>
#include <dlfcn.h>

// This Mac build tool edits the existing catalog so Spotify's other assets
// keep their names, appearance variants and rendition keys.
typedef struct {
    uint16_t attribute;
    uint16_t value;
} AssetKeyToken;

enum {
    AssetPart = 2,
    AssetIdentifier = 17,
    VectorPart = 181,
    BitmapIconPart = 220,
    AttributeCount = 256,
};

@interface NSObject (AssetStorage)
- (instancetype)initWithPath:(NSString *)path;
- (instancetype)initWithPath:(NSString *)path forWriting:(BOOL)writing;
- (NSData *)keyFormatData;
- (const AssetKeyToken *)renditionKeyForName:(const char *)name hotSpot:(CGPoint *)hotSpot;
- (void)enumerateKeysAndObjectsWithoutIgnoringUsingBlock:
    (BOOL (^)(const AssetKeyToken *tokens, const void *bytes, size_t length))block;
- (NSData *)assetForKey:(NSData *)key;
- (BOOL)setAsset:(NSData *)asset forKey:(NSData *)key;
- (BOOL)writeToDiskAndCompact:(BOOL)compact;
@end

static uint16_t identifier(id storage, const char *name, size_t count) {
    const AssetKeyToken *tokens = [storage renditionKeyForName:name hotSpot:NULL];
    for (size_t i = 0; tokens && i < count && tokens[i].attribute; i++) {
        if (tokens[i].attribute == AssetIdentifier) return tokens[i].value;
    }
    return 0;
}

static NSDictionary<NSData *, NSData *> *appIconKeys(id storage) {
    NSData *format = [storage keyFormatData];
    if (format.length < 3 * sizeof(uint32_t)) return nil;
    const uint32_t *words = format.bytes;
    size_t count = words[2];
    if (!count || count >= AttributeCount || format.length != (3 + count) * sizeof(*words)) return nil;
    const uint32_t *order = words + 3;
    for (size_t i = 0; i < count; i++) {
        if (order[i] >= AttributeCount) return nil;
    }

    uint16_t logo = identifier(storage, "AppIcon_Assets/Logo", count);
    uint16_t icon = identifier(storage, "AppIcon", count);
    if (!logo || !icon) return nil;

    NSMutableDictionary<NSData *, NSData *> *keys = [NSMutableDictionary dictionary];
    [storage enumerateKeysAndObjectsWithoutIgnoringUsingBlock:^BOOL(
        const AssetKeyToken *tokens, __unused const void *bytes, __unused size_t length
    ) {
        uint16_t attributes[AttributeCount] = {0};
        for (size_t i = 0; i < count && tokens[i].attribute; i++) {
            if (tokens[i].attribute >= AttributeCount) return YES;
            attributes[tokens[i].attribute] = tokens[i].value;
        }
        uint16_t part = attributes[AssetPart];
        uint16_t name = attributes[AssetIdentifier];
        if (!(part == VectorPart && name == logo) && !(part == BitmapIconPart && name == icon)) return YES;

        // The compiled icon and Spotify catalog can assign different IDs and
        // attribute orders. Match appearances and device families by traits.
        uint16_t serialized[AttributeCount];
        for (size_t i = 0; i < count; i++) serialized[i] = attributes[order[i]];
        attributes[AssetIdentifier] = 0;
        NSData *traits = [NSData dataWithBytes:attributes length:sizeof(attributes)];
        keys[traits] = [NSData dataWithBytes:serialized length:count * sizeof(*serialized)];
        return YES;
    }];
    return keys;
}

static BOOL replaceAppIcon(NSString *source, NSString *destination) {
    if (!dlopen("/System/Library/PrivateFrameworks/CoreUI.framework/CoreUI", RTLD_LAZY | RTLD_LOCAL)) return NO;
    Class reader = NSClassFromString(@"CUICommonAssetStorage");
    Class writer = NSClassFromString(@"CUIMutableCommonAssetStorage");
    id compiled = [[reader alloc] initWithPath:source];
    id original = [[reader alloc] initWithPath:destination];
    NSDictionary *incoming = appIconKeys(compiled);
    NSDictionary *existing = appIconKeys(original);

    // Spotify 9.2.2 has one logo vector and light, dark and tinted bitmaps
    // for each of iPhone and iPad.
    if (existing.count != 7) return NO;
    id patched = [[writer alloc] initWithPath:destination forWriting:YES];
    if (!patched) return NO;
    for (NSData *traits in existing) {
        NSData *key = incoming[traits];
        NSData *asset = key ? [compiled assetForKey:key] : nil;
        if (!asset || ![patched setAsset:asset forKey:existing[traits]]) return NO;
    }
    return [patched writeToDiskAndCompact:YES];
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        if (argc == 3 && replaceAppIcon(@(argv[1]), @(argv[2]))) return EXIT_SUCCESS;
        fputs("Could not replace the Lyssna app icon in the Spotify asset catalog.\n", stderr);
        return EXIT_FAILURE;
    }
}
