#import <UIKit/UIKit.h>
#import <AVFoundation/AVFoundation.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import <os/log.h>
#include <math.h>
#include <string.h>

@interface LyssnaSpotifyBridge : NSObject
+ (void)bindSeek:(BOOL (^)(double seconds))seek command:(BOOL (^)(NSString *command))command;
+ (void)bindCreatorPlaybackRefresh:(void (^)(void))refresh;
+ (void)bindRepeatMode:(BOOL (^)(NSString *))setMode;
+ (void)receiveCreatorPlayback:(NSDictionary *)track position:(double)position rate:(double)rate playbackID:(NSString *)playbackID;
+ (void)bindPlaylistLoad:(BOOL (^)(NSString *, void (^)(NSArray *)))load
                   play:(BOOL (^)(NSString *, NSArray *, NSInteger, BOOL))play;
+ (void)bindRecordingSearch:(BOOL (^)(NSString *, void (^)(NSArray *)))search;
+ (void)showPlaylistListeningNote:(NSString *)note;
+ (void)bindWrappedPlaylistLibrary:(BOOL (^)(NSString *, BOOL, void (^)(NSInteger)))library;
+ (void)installPlaylistPickerShortcuts:(UIViewController *)controller;
+ (void)bindTrackPlayback:(BOOL (^)(NSString *))play;
+ (void)bindTrackLibrary:(BOOL (^)(NSString *, NSNumber *, void (^)(NSNumber *)))library;
+ (void)bindDJPrompt:(BOOL (^)(NSString *, NSString *))send start:(BOOL (^)(NSString *))start;
+ (BOOL)isDJPlaylistURI:(NSString *)uri;
+ (void)receiveTrack:(NSDictionary *)track position:(double)position rate:(double)rate queue:(NSArray *)queue
             context:(NSDictionary *)context;
+ (void)receiveArtwork:(UIImage *)image source:(NSString *)source;
+ (void)openSettings:(BOOL)settings from:(UIViewController *)controller;
+ (void)openPlaybackShortcut:(NSString *)shortcut from:(UIViewController *)controller;
+ (BOOL)openFullscreenFromHardwareKey;
+ (void)receiveHardwareKeyboardEvent:(UIPressesEvent *)event;
+ (void)openRandomPlaylist:(NSString *)uri inWindow:(UIWindow *)window;
+ (void)openLocalPlaylistTrack:(NSString *)track inPlaylist:(NSString *)playlist;
+ (void)openMenuFrom:(UIViewController *)controller atBottom:(BOOL)bottom;
+ (void)receiveLyrics:(NSData *)data forURI:(NSString *)uri;
+ (void)invalidateLyricsForURI:(NSString *)uri;
+ (void)replaceLyricsInView:(UIView *)view container:(UIView *)container fromController:(UIViewController *)controller compact:(BOOL)compact;
+ (void)resetLyricsInCell:(UICollectionViewCell *)cell;
@end

@interface LyssnaArtworkPlayerView : UIView
- (void)setArtworkURL:(NSURL *)url;
- (void)setPlaying:(BOOL)playing;
- (void)stop;
@end

@interface LyssnaConnectPublication : NSObject
@property (nonatomic, readonly) NSURLRequest *request;
@property (nonatomic, readonly) NSData *uploadData;
+ (NSString *)displayName;
+ (void)observeRoute;
+ (LyssnaConnectPublication *)updateRequest:(NSURLRequest *)request uploadData:(NSData *)body;
@end

@interface LyssnaStartupBranding : NSObject
+ (void)applyToController:(UIViewController *)controller;
+ (void)restoreController:(UIViewController *)controller;
+ (void)refreshImageView:(UIImageView *)view;
+ (UIImage *)replacementForImageView:(UIImageView *)view incoming:(UIImage *)image;
@end

static NSString *const PlayerPage = @"_TtC21NowPlaying_ScrollImpl23NPVScrollViewController";
static NSString *const PlayerFooter = @"_TtC20NowPlaying_ModesImpl18FooterElementsUnit";
static NSString *const PlayerInformation = @"_TtC20NowPlaying_ModesImpl23InformationElementsUnit";
static NSString *const CompactPlayer = @"_TtC18NowPlaying_BarImpl27NowPlayingBarViewController";
static NSString *const PreferencesPage = @"_TtC21Settings_PlatformImpl26SettingsListViewController";
static NSString *const ProfilePage = @"_TtC23SideDrawer_ListPageImpl18ListViewController";
static NSString *const ElementCell = @"_TtC12Element_List18CollectionViewCell";
static NSString *const LyricsCard = @"_TtC22Lyrics_CardElementImpl8CardView";
static NSString *const CanvasLyricsElement = @"_TtC17Canvas_CommonImpl33CanvasNowPlayingLyricsElementView";
static NSString *const CanvasLyrics = @"_TtC17Canvas_CommonImpl26CanvasNowPlayingLyricsView";
static NSString *const InlineLyricsElement = @"_TtC25Lyrics_NPVElementsKitImpl24LyricsElementWrapperView";
static NSString *const InlineLyricsLine = @"_TtC25Lyrics_NPVElementsKitImpl23SyncedLineContainerView";
static NSString *const StatefulPlayer = @"_TtC23NowPlaying_PlatformImpl28StatefulPlayerImplementation";

static BOOL matchesType(const char *type, char expected) {
    while (*type && strchr("rnNoORV", *type)) type++;
    return *type == expected || (expected == 'B' && *type == 'c');
}

static Method compatibleMethod(Class cls, SEL selector, const char *expected) {
    Method method = class_getInstanceMethod(cls, selector);
    if (!method || method_getNumberOfArguments(method) + 1 != strlen(expected)) return NULL;

    char type[32] = {0};
    method_getReturnType(method, type, sizeof(type));
    if (!matchesType(type, expected[0])) return NULL;
    for (unsigned int index = 1; expected[index]; index++) {
        method_getArgumentType(method, index - 1, type, sizeof(type));
        if (!matchesType(type, expected[index])) return NULL;
    }
    return method;
}

// Adding an override first keeps inherited selectors confined to the target subclass.
static BOOL installMethod(Class cls, SEL selector, const char *types, IMP replacement, IMP *original) {
    Method method = compatibleMethod(cls, selector, types);
    if (!method) return NO;
    *original = method_getImplementation(method);
    if (!class_addMethod(cls, selector, replacement, method_getTypeEncoding(method))) {
        method_setImplementation(method, replacement);
    }
    return YES;
}

static BOOL hookLayout(NSString *name, void (^after)(UIViewController *controller)) {
    Class cls = NSClassFromString(name);
    if (![cls isSubclassOfClass:UIViewController.class]) return NO;
    SEL selector = @selector(viewDidLayoutSubviews);
    __block IMP original;
    IMP replacement = imp_implementationWithBlock(^(UIViewController *controller) {
        ((void (*)(id, SEL))original)(controller, selector);
        after(controller);
    });
    if (installMethod(cls, selector, "v@:", replacement, &original)) return YES;
    imp_removeBlock(replacement);
    return NO;
}

static void hookStartupBranding(void) {
    NSString *name = @"_TtC30ContainerUI_RootUIInternalImpl20LaunchViewController";
    Class controller = NSClassFromString(name);
    if (![controller isSubclassOfClass:UIViewController.class] ||
        ![NSBundle.mainBundle URLForResource:@"LyssnaLaunchLogo" withExtension:@"png"]) return;

    SEL loaded = @selector(viewDidLoad);
    SEL disappeared = @selector(viewDidDisappear:);
    SEL setImage = @selector(setImage:);
    SEL layout = @selector(layoutSubviews);
    __block IMP loadOriginal, disappearOriginal, setOriginal, layoutOriginal;
    IMP load = imp_implementationWithBlock(^(UIViewController *viewController) {
        ((void (*)(id, SEL))loadOriginal)(viewController, loaded);
        [LyssnaStartupBranding applyToController:viewController];
    });
    IMP disappear = imp_implementationWithBlock(^(UIViewController *viewController, BOOL animated) {
        ((void (*)(id, SEL, BOOL))disappearOriginal)(viewController, disappeared, animated);
        [LyssnaStartupBranding restoreController:viewController];
    });
    IMP image = imp_implementationWithBlock(^(UIImageView *view, UIImage *incoming) {
        UIImage *replacement = NSThread.isMainThread
            ? [LyssnaStartupBranding replacementForImageView:view incoming:incoming] : nil;
        ((void (*)(id, SEL, id))setOriginal)(view, setImage, replacement ?: incoming);
    });
    IMP imageLayout = imp_implementationWithBlock(^(UIImageView *view) {
        ((void (*)(id, SEL))layoutOriginal)(view, layout);
        [LyssnaStartupBranding refreshImageView:view];
    });
    if (!installMethod(controller, loaded, "v@:", load, &loadOriginal)) imp_removeBlock(load);
    if (!installMethod(controller, disappeared, "v@:B", disappear, &disappearOriginal)) imp_removeBlock(disappear);
    if (!installMethod(UIImageView.class, setImage, "v@:@", image, &setOriginal)) imp_removeBlock(image);
    if (!installMethod(UIImageView.class, layout, "v@:", imageLayout, &layoutOriginal)) imp_removeBlock(imageLayout);
    hookLayout(name, ^(UIViewController *viewController) { [LyssnaStartupBranding applyToController:viewController]; });
}

static IMP checkedImplementation(id object, SEL selector, const char *types) {
    Method method = object ? compatibleMethod(object_getClass(object), selector, types) : NULL;
    return method ? method_getImplementation(method) : NULL;
}

static id readObject(id object, SEL selector) {
    IMP implementation = checkedImplementation(object, selector, "@@:");
    return implementation ? ((id (*)(id, SEL))implementation)(object, selector) : nil;
}

static double readTime(id object, SEL selector, double fallback) {
    IMP implementation = checkedImplementation(object, selector, "d@:");
    if (!implementation) return fallback;
    double value = ((double (*)(id, SEL))implementation)(object, selector);
    return isfinite(value) ? value : fallback;
}

static BOOL readFlag(id object, SEL selector, BOOL fallback) {
    IMP implementation = checkedImplementation(object, selector, "B@:");
    return implementation ? ((BOOL (*)(id, SEL))implementation)(object, selector) : fallback;
}

static BOOL setFlag(id object, SEL selector, BOOL value) {
    IMP implementation = checkedImplementation(object, selector, "v@:B");
    if (!implementation) return NO;
    ((void (*)(id, SEL, BOOL))implementation)(object, selector, value);
    return YES;
}

static BOOL writeObject(id object, SEL selector, id value) {
    IMP implementation = checkedImplementation(object, selector, "v@:@");
    if (!implementation) return NO;
    ((void (*)(id, SEL, id))implementation)(object, selector, value);
    return YES;
}

static NSString *stringValue(id value) {
    if ([value isKindOfClass:NSString.class]) return value;
    if ([value isKindOfClass:NSURL.class]) return [(NSURL *)value absoluteString];
    if ([value isKindOfClass:NSNumber.class]) return [(NSNumber *)value stringValue];
    return nil;
}

static NSString *firstMetadata(NSDictionary *metadata, NSArray<NSString *> *keys) {
    for (NSString *key in keys) {
        NSString *value = stringValue(metadata[key]);
        if (value.length) return value;
    }
    return nil;
}

static void setText(NSMutableDictionary *row, NSString *key, NSString *value) {
    if (value.length) row[key] = value;
}

static BOOL isAllTimeListenPlaylist(NSString *uri, NSString *format) {
    return [uri isEqualToString:@"spotify:playlist:37i9dQZF1CKMFBxUbxRIAg"] ||
        (format.length < 80 && [format hasPrefix:@"all-time-"]);
}

static NSDictionary *playlistListeningFields(id attributes) {
    if (![attributes isKindOfClass:NSDictionary.class]) return nil;
    NSDictionary *fields = attributes;
    NSString *value = stringValue(fields[@"playCount"]);
    if (!value.length || value.length > 16 ||
        [value rangeOfString:@"^[0-9]+$" options:NSRegularExpressionSearch].location == NSNotFound ||
        value.longLongValue > 9007199254740991LL) return nil;
    NSString *note = [stringValue(fields[@"recsplanation"]) stringByTrimmingCharactersInSet:
        NSCharacterSet.whitespaceAndNewlineCharacterSet];
    return note.length > 0 && note.length <= 300 ? @{@"playCount": value, @"recsplanation": note} : @{@"playCount": value};
}

static NSString *trackMetadata(id track, NSDictionary *metadata, NSString *key) {
    NSString *value = firstMetadata(metadata, @[key]);
    SEL selector = NSSelectorFromString(@"metadataValueForKey:");
    IMP getter = checkedImplementation(track, selector, "@@:@");
    if (!value.length && getter) value = stringValue(((id (*)(id, SEL, id))getter)(track, selector, key));
    return value;
}

static NSURL *coverImageURL(NSString *artwork);

static NSDictionary *trackPayload(id track, double duration) {
    NSString *uri = stringValue(readObject(track, NSSelectorFromString(@"URI")));
    if (![uri hasPrefix:@"spotify:track:"] && ![uri hasPrefix:@"spotify:local:"]) return nil;

    id metadataObject = readObject(track, NSSelectorFromString(@"metadata"));
    NSDictionary *metadata = [metadataObject isKindOfClass:NSDictionary.class] ? metadataObject : @{};
    NSMutableDictionary *payload = [NSMutableDictionary dictionaryWithObject:uri forKey:@"uri"];
    setText(payload, @"title", stringValue(readObject(track, NSSelectorFromString(@"trackTitle"))) ?: firstMetadata(metadata, @[@"title"]));
    setText(payload, @"artist", stringValue(readObject(track, NSSelectorFromString(@"artistName"))) ?: firstMetadata(metadata, @[@"artist_name"]));
    setText(payload, @"album", stringValue(readObject(track, NSSelectorFromString(@"albumTitle"))) ?: firstMetadata(metadata, @[@"album_title"]));
    setText(payload, @"albumURI", stringValue(readObject(track, NSSelectorFromString(@"albumURI"))) ?: firstMetadata(metadata, @[@"album_uri"]));
    setText(payload, @"releaseYear", firstMetadata(metadata, @[@"album_year", @"album_release_date", @"release_year", @"release_date"]));
    if (duration > 0) {
        NSMutableArray *artists = [NSMutableArray array];
        NSString *name = firstMetadata(metadata, @[@"artist_name"]) ?: payload[@"artist"];
        NSString *artistURI = stringValue(readObject(track, NSSelectorFromString(@"artistURI"))) ?: firstMetadata(metadata, @[@"artist_uri"]);
        if (name.length) [artists addObject:@{@"name": name, @"uri": artistURI ?: @""}];
        for (NSUInteger index = 1; index < 10; index++) {
            name = stringValue(metadata[[NSString stringWithFormat:@"artist_name:%lu", (unsigned long)index]]);
            if (!name.length) break;
            artistURI = stringValue(metadata[[NSString stringWithFormat:@"artist_uri:%lu", (unsigned long)index]]);
            [artists addObject:@{@"name": name, @"uri": artistURI ?: @""}];
        }
        if (artists.count) payload[@"artists"] = artists;
    }
    NSString *artwork = firstMetadata(metadata, @[@"image_large_url", @"image_xlarge_url"]);
    if (!coverImageURL(artwork)) {
        artwork = stringValue(readObject(track, NSSelectorFromString(@"imageURL"))) ?: firstMetadata(metadata, @[@"image_url"]);
    }
    setText(payload, @"artwork", artwork);
    setText(payload, @"artistArtwork", firstMetadata(metadata, @[@"artist_image_large_url", @"artist_image_url", @"artist_portrait_url"]));
    setText(payload, @"isrc", firstMetadata(metadata, @[@"isrc", @"track_isrc", @"external_id_isrc"]));
    setText(payload, @"upc", firstMetadata(metadata, @[@"upc", @"album_upc", @"ean", @"gtin"]));
    setText(payload, @"canvas", trackMetadata(track, metadata, @"canvas.url"));
    setText(payload, @"canvasType", trackMetadata(track, metadata, @"canvas.type"));
    if (duration <= 0) duration = firstMetadata(metadata, @[@"duration_ms"]).doubleValue / 1000.0;
    if (isfinite(duration) && duration > 0) payload[@"duration"] = @(duration);
    return payload;
}

#pragma mark - Playback

static __weak id activePlayer;
static __weak id playlistContentService;
static __weak id recordingSearchService;
static __weak id playlistLibraryService;
static NSMapTable *playbackControllers;
static NSDictionary *currentTrack;
static NSString *orderedContextURI;
static NSString *orderedPlaylistURI;
static NSString *narrationURI;
static BOOL currentTrackPlaying;
static IMP originalStateChanged;
static IMP originalSubscriptionState;
static IMP originalPlaybackInit;
static BOOL usesStateRestrictions;

static id underlyingPlayer(id candidate) {
    Protocol *playerProtocol = NSProtocolFromString(@"SPTPlayer");
    Protocol *statefulProtocol = NSProtocolFromString(@"SPTStatefulPlayer");
    if (!playerProtocol) return nil;
    if ([candidate conformsToProtocol:playerProtocol]) return candidate;
    if (!statefulProtocol || ![candidate conformsToProtocol:statefulProtocol]) return nil;
    id player = readObject(candidate, NSSelectorFromString(@"player"));
    return [player conformsToProtocol:playerProtocol] ? player : nil;
}

static id authorizedController(void) {
    id player = activePlayer;
    id controller = player ? [playbackControllers objectForKey:player] : nil;
    if ((!currentTrack && !narrationURI) || !controller ||
        underlyingPlayer(readObject(controller, NSSelectorFromString(@"player"))) != player) return nil;
    return readFlag(controller, NSSelectorFromString(@"isInAdBreak"), YES) ? nil : controller;
}

static id controlledState(id player) {
    id state = readObject(player, NSSelectorFromString(@"state"));
    NSString *uri = stringValue(readObject(readObject(state, NSSelectorFromString(@"track")), NSSelectorFromString(@"URI")));
    return ![uri isEqualToString:(narrationURI ?: currentTrack[@"uri"])] || readFlag(state, NSSelectorFromString(@"isLoading"), YES)
        ? nil : state;
}

static BOOL allowsAction(id state, NSString *restriction) {
    id restrictions = readObject(state, NSSelectorFromString(@"restrictions"));
    return !readFlag(restrictions, NSSelectorFromString(restriction), YES);
}

static BOOL validPlaylistURI(NSString *uri) {
    return uri.length == 39 && [uri rangeOfString:@"^spotify:playlist:[a-zA-Z0-9]{22}$"
                                         options:NSRegularExpressionSearch].location != NSNotFound;
}

static BOOL validAlbumURI(NSString *uri) {
    return uri.length == 36 && [uri rangeOfString:@"^spotify:album:[a-zA-Z0-9]{22}$"
                                         options:NSRegularExpressionSearch].location != NSNotFound;
}

static BOOL validPlaylistTrackURI(NSString *uri) {
    return [uri isKindOfClass:NSString.class] && uri.length <= 512 &&
        ([uri hasPrefix:@"spotify:local:"] ||
         [uri rangeOfString:@"^spotify:track:[a-zA-Z0-9]{22}$" options:NSRegularExpressionSearch].location != NSNotFound);
}

static BOOL validPlaylistFolderURI(NSString *uri) {
    return uri.length > 0 && uri.length <= 256 && [uri rangeOfString:@"^spotify:user:[^:\\s]+:folder:[a-zA-Z0-9_-]+$"
                                           options:NSRegularExpressionSearch].location != NSNotFound;
}

typedef id (*PlaylistOptionsInitializer)(__attribute__((ns_consumed)) id, SEL, NSUInteger, id) __attribute__((ns_returns_retained));
typedef id (*PlaylistTrackInitializer)(__attribute__((ns_consumed)) id, SEL, id, id, id, id) __attribute__((ns_returns_retained));
typedef id (*PlaylistSkipInitializer)(__attribute__((ns_consumed)) id, SEL, id) __attribute__((ns_returns_retained));

static BOOL fetchHostContent(NSString *uri, void (^completion)(NSArray *)) {
    BOOL library = [uri isEqualToString:@"spotify:collection:playlists"] || validPlaylistFolderURI(uri);
    BOOL album = usesStateRestrictions && validAlbumURI(uri);
    BOOL localFiles = usesStateRestrictions && [uri isEqualToString:@"spotify:local-files"];
    if ((!library && !album && !localFiles && !validPlaylistURI(uri)) || !completion) return NO;
    id controller = readObject(playlistContentService, NSSelectorFromString(@"provideContentController"));
    SEL resolve = NSSelectorFromString(@"resolveChildContentOfParentWithURI:options:requestOrigin:withCompletionHandler:");
    IMP resolveMethod = checkedImplementation(controller, resolve, "v@:@@@@");
    SEL initialize = NSSelectorFromString(@"initWithLimit:debugLogTags:");
    id options = [NSClassFromString(@"SPTExternalIntegrationContentRequestOptionsModel") alloc];
    IMP initMethod = checkedImplementation(options, initialize, "@@:Q@");
    if (!resolveMethod || !initMethod) return NO;
    NSUInteger limit = album ? 500 : 2000;
    options = ((PlaylistOptionsInitializer)initMethod)(options, initialize, limit, @[]);
    NSURL *parent = [NSURL URLWithString:uri];
    if (!options || !parent) return NO;
    __block BOOL finished = NO;
    void (^finish)(NSArray *) = ^(NSArray *rows) {
        if (finished) return;
        finished = YES;
        completion(rows);
    };
    if (album || localFiles) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 4 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ finish(@[]); });
    }
    void (^receive)(id, id) = ^(id response, id error) {
        id items = [response isKindOfClass:NSArray.class] ? response : readObject(response, NSSelectorFromString(@"items"));
        id listFormat = readObject(response, NSSelectorFromString(@"formatListData"));
        NSString *playlistFormat = stringValue(readObject(listFormat, NSSelectorFromString(@"type")));
        NSMutableArray *rows = [NSMutableArray array];
        BOOL complete = !album && !localFiles;
        if ([items isKindOfClass:NSArray.class] && (complete || (!error && [items count] < limit))) {
            NSUInteger count = MIN([items count], limit);
            for (NSUInteger i = 0; i < count; i++) {
                id item = items[i];
                NSString *itemURI = stringValue(readObject(item, NSSelectorFromString(@"URI")));
                if (library) {
                    if (!validPlaylistURI(itemURI) && !validPlaylistFolderURI(itemURI)) continue;
                } else if ((album && ![itemURI hasPrefix:@"spotify:track:"]) ||
                           (localFiles && ![itemURI hasPrefix:@"spotify:local:"]) || !validPlaylistTrackURI(itemURI) ||
                           readFlag(item, NSSelectorFromString(@"isContainer"), YES) ||
                           readFlag(item, NSSelectorFromString(@"is19PlusContent"), NO)) {
                    continue;
                }
                NSMutableDictionary *row = [@{@"uri": itemURI} mutableCopy];
                setText(row, @"title", stringValue(readObject(item, NSSelectorFromString(@"title"))));
                if (library) {
                    setText(row, @"image", stringValue(readObject(item, NSSelectorFromString(@"imageURI"))));
                } else {
                    setText(row, @"artist", stringValue(readObject(item, NSSelectorFromString(@"subtitle"))));
                    setText(row, @"uid", stringValue(readObject(item, NSSelectorFromString(@"UID"))));
                    if (validPlaylistURI(uri)) {
                        id metadata = readObject(item, NSSelectorFromString(@"metadata"));
                        NSDictionary *fields = [metadata isKindOfClass:NSDictionary.class] ? metadata : nil;
                        NSString *format = stringValue(readObject(item, NSSelectorFromString(@"formatListType")));
                        format = format ?: stringValue(fields[@"formatListType"]) ?: playlistFormat;
                        if (isAllTimeListenPlaylist(uri, format)) {
                            id attributes = readObject(item, NSSelectorFromString(@"formatListAttributes")) ?: fields[@"formatListAttributes"] ?: fields;
                            [row addEntriesFromDictionary:playlistListeningFields(attributes) ?: @{}];
                        }
                    }
                }
                [rows addObject:row];
            }
        }
        dispatch_async(dispatch_get_main_queue(), ^{ finish(rows); });
    };
    ((void (*)(id, SEL, id, id, id, id))resolveMethod)(controller, resolve, parent, options, nil, receive);
    return YES;
}

static BOOL searchSpotifyRecordings(NSString *query, void (^completion)(NSArray *)) {
    if (!query.length || query.length > 1025 || !completion) return NO;
    id controller = readObject(recordingSearchService, NSSelectorFromString(@"provideSearchController"));
    SEL selector = NSSelectorFromString(@"searchWithQuery:limit:offset:completionHandler:");
    IMP search = checkedImplementation(controller, selector, "v@:@QQ@");
    NSString *trackSection = stringValue(readObject(NSClassFromString(@"SPTExternalIntegrationSearchConstants"),
                                                    NSSelectorFromString(@"tracks")));
    if (!search || !trackSection.length) return NO;

    __block BOOL finished = NO;
    void (^finish)(NSArray *) = ^(NSArray *rows) {
        if (finished) return;
        finished = YES;
        completion(rows);
    };
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ finish(@[]); });
    void (^receive)(id, id) = ^(id response, id error) {
        NSMutableArray *rows = [NSMutableArray array];
        id sections = error ? nil : readObject(response, NSSelectorFromString(@"sections"));
        if ([sections isKindOfClass:NSArray.class] && [sections count] <= 12) {
            for (id section in sections) {
                if (![stringValue(readObject(section, NSSelectorFromString(@"type"))) isEqualToString:trackSection]) continue;
                id items = readObject(section, NSSelectorFromString(@"items"));
                if (![items isKindOfClass:NSArray.class] || [items count] > 10) continue;
                for (id item in items) {
                    NSString *uri = stringValue(readObject(item, NSSelectorFromString(@"URI")));
                    NSString *title = stringValue(readObject(item, NSSelectorFromString(@"title")));
                    if (![uri hasPrefix:@"spotify:track:"] || !validPlaylistTrackURI(uri) || !title.length) continue;
                    NSMutableDictionary *row = [@{@"uri": uri, @"title": title} mutableCopy];
                    setText(row, @"artist", stringValue(readObject(item, NSSelectorFromString(@"subtitle"))));
                    setText(row, @"album", stringValue(readObject(item, NSSelectorFromString(@"albumName"))));
                    setText(row, @"isrc", stringValue(readObject(item, NSSelectorFromString(@"isrc"))));
                    setText(row, @"duration_ms", stringValue(readObject(item, NSSelectorFromString(@"durationMs"))));
                    [rows addObject:row];
                }
            }
        }
        dispatch_async(dispatch_get_main_queue(), ^{ finish(rows); });
    };
    ((void (*)(id, SEL, id, NSUInteger, NSUInteger, id))search)(controller, selector, query, 10, 0, receive);
    return YES;
}

typedef NS_ENUM(NSInteger, WrappedPlaylistLibraryState) {
    WrappedPlaylistUnavailable,
    WrappedPlaylistAvailable,
    WrappedPlaylistSaved,
    WrappedPlaylistSaveFailed,
};

static BOOL updateTrackLibrary(NSString *uri, NSNumber *wanted, void (^completion)(NSNumber *)) {
    if (!completion || ![uri hasPrefix:@"spotify:track:"] || !validPlaylistTrackURI(uri)) return NO;
    id service = playlistLibraryService;
    id controller = readObject(service, NSSelectorFromString(@"provideCollectionController"));
    NSURL *track = [NSURL URLWithString:uri];
    SEL contains = NSSelectorFromString(@"collectionContainsContentWithURI:completionHandler:");
    SEL canAdd = NSSelectorFromString(@"canAddItemToCollectionWithURI:");
    SEL add = NSSelectorFromString(@"addContentToCollectionWithURI:fromContext:completionHandler:");
    SEL remove = NSSelectorFromString(@"removeContentFromCollectionWithURI:completionHandler:");
    IMP membership = checkedImplementation(controller, contains, "v@:@@");
    IMP eligible = checkedImplementation(controller, canAdd, "B@:@");
    IMP insert = checkedImplementation(controller, add, "v@:@@@");
    IMP erase = checkedImplementation(controller, remove, "v@:@@");
    if (!track || !membership || !eligible || !insert || !erase) return NO;

    static NSMutableSet<NSString *> *pending;
    if (wanted) {
        if (!pending) pending = [NSMutableSet set];
        if ([pending containsObject:uri]) return NO;
        [pending addObject:uri];
    }
    __block BOOL finished = NO;
    void (^finish)(NSNumber *) = ^(NSNumber *liked) {
        if (finished) return;
        finished = YES;
        if (wanted) [pending removeObject:uri];
        completion(service == playlistLibraryService ? liked : nil);
    };
    void (^readMembership)(void (^)(BOOL)) = ^(void (^receive)(BOOL)) {
        ((void (*)(id, SEL, id, id))membership)(controller, contains, track, ^(BOOL liked) {
            dispatch_async(dispatch_get_main_queue(), ^{ if (!finished) receive(liked); });
        });
    };
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (wanted ? 10 : 4) * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        finish(nil);
    });
    readMembership(^(BOOL liked) {
        if (!wanted || liked == wanted.boolValue) {
            finish(@(liked));
            return;
        }
        if (service != playlistLibraryService ||
            (wanted.boolValue && !((BOOL (*)(id, SEL, id))eligible)(controller, canAdd, track))) {
            finish(nil);
            return;
        }
        void (^verify)(BOOL) = ^(__unused BOOL accepted) {
            dispatch_async(dispatch_get_main_queue(), ^{
                if (finished) return;
                readMembership(^(BOOL confirmed) {
                    if (confirmed == wanted.boolValue) {
                        finish(@(confirmed));
                    } else {
                        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), dispatch_get_main_queue(), ^{
                            if (finished) return;
                            readMembership(^(BOOL retried) { finish(retried == wanted.boolValue ? @(retried) : nil); });
                        });
                    }
                });
            });
        };
        if (wanted.boolValue) {
            ((void (*)(id, SEL, id, id, id))insert)(controller, add, track, track, verify);
        } else {
            ((void (*)(id, SEL, id, id))erase)(controller, remove, track, verify);
        }
    });
    return YES;
}

static BOOL updateWrappedPlaylistLibrary(NSString *uri, BOOL save, void (^completion)(NSInteger)) {
    if (!validPlaylistURI(uri) || !completion) return NO;
    id service = playlistLibraryService;
    id controller = readObject(service, NSSelectorFromString(@"provideCollectionController"));
    NSURL *playlist = [NSURL URLWithString:uri];
    SEL contains = NSSelectorFromString(@"collectionContainsContentWithURI:completionHandler:");
    SEL canAdd = NSSelectorFromString(@"canAddItemToCollectionWithURI:");
    SEL add = NSSelectorFromString(@"addContentToCollectionWithURI:fromContext:completionHandler:");
    IMP membership = checkedImplementation(controller, contains, "v@:@@");
    IMP eligible = checkedImplementation(controller, canAdd, "B@:@");
    IMP insert = checkedImplementation(controller, add, "v@:@@@");
    if (!playlist || !membership || !eligible || !insert) return NO;
    static NSMutableSet<NSString *> *pendingSaves;
    if (save) {
        if (!pendingSaves) pendingSaves = [NSMutableSet set];
        if ([pendingSaves containsObject:uri]) return NO;
        [pendingSaves addObject:uri];
    }

    __block BOOL finished = NO;
    void (^finish)(WrappedPlaylistLibraryState) = ^(WrappedPlaylistLibraryState result) {
        if (finished) return;
        finished = YES;
        if (save) [pendingSaves removeObject:uri];
        completion(service == playlistLibraryService ? result : WrappedPlaylistUnavailable);
    };
    void (^readMembership)(void (^)(BOOL)) = ^(void (^receive)(BOOL)) {
        ((void (*)(id, SEL, id, id))membership)(controller, contains, playlist, ^(BOOL saved) {
            dispatch_async(dispatch_get_main_queue(), ^{ if (!finished) receive(saved); });
        });
    };
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (save ? 10 : 4) * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        finish(save ? WrappedPlaylistSaveFailed : WrappedPlaylistUnavailable);
    });
    readMembership(^(BOOL saved) {
        if (saved) {
            finish(WrappedPlaylistSaved);
        } else if (service != playlistLibraryService ||
                   !((BOOL (*)(id, SEL, id))eligible)(controller, canAdd, playlist)) {
            finish(WrappedPlaylistUnavailable);
        } else if (!save) {
            finish(WrappedPlaylistAvailable);
        } else {
            ((void (*)(id, SEL, id, id, id))insert)(controller, add, playlist, playlist, ^(__unused BOOL accepted) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    if (finished) return;
                    readMembership(^(BOOL confirmed) {
                        if (confirmed) {
                            finish(WrappedPlaylistSaved);
                        } else {
                            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), dispatch_get_main_queue(), ^{
                                if (finished) return;
                                readMembership(^(BOOL retried) {
                                    finish(retried ? WrappedPlaylistSaved : WrappedPlaylistSaveFailed);
                                });
                            });
                        }
                    });
                });
            });
        }
    });
    return YES;
}

static BOOL playHostContext(id context, id options) {
    id player = activePlayer;
    id state = controlledState(player);
    if (!context || !options || !allowsAction(state, @"disallowInterruptingPlayback")) return NO;
    SEL start = NSSelectorFromString(@"playContext:options:");
    IMP play = checkedImplementation(player, start, "@@:@@");
    return play && ((id (*)(id, SEL, id, id))play)(player, start, context, options);
}

static BOOL playOrderedTracks(NSArray<NSDictionary *> *rows, NSInteger index, NSString *playlist, BOOL preserveOptions) {
    if (rows.count > 2000 || index < 0 || (NSUInteger)index >= rows.count) return NO;
    Class contextClass = NSClassFromString(@"SPTPlayerContext");
    SEL create = NSSelectorFromString(@"contextWithTracks:");
    IMP contextWithTracks = checkedImplementation(contextClass, create, "@@:@");
    Class trackClass = NSClassFromString(@"SPTPlayerTrack");
    SEL initTrack = NSSelectorFromString(@"initWithURI:albumURI:artistURI:andUID:");
    if (!contextWithTracks || !trackClass) return NO;

    NSMutableArray *tracks = [NSMutableArray arrayWithCapacity:rows.count];
    NSString *selectedUID = nil;
    for (NSDictionary *row in rows) {
        NSString *uri = row[@"uri"];
        if (!validPlaylistTrackURI(uri)) return NO;
        id track = [trackClass alloc];
        IMP initialize = checkedImplementation(track, initTrack, "@@:@@@@");
        if (!initialize) return NO;
        NSString *uid = [row[@"uid"] length] ? row[@"uid"] : NSUUID.UUID.UUIDString;
        track = ((PlaylistTrackInitializer)initialize)(track, initTrack, uri, nil, nil, uid);
        if (!track) return NO;
        if (tracks.count == (NSUInteger)index) selectedUID = uid;
        [tracks addObject:track];
    }

    id context = ((id (*)(id, SEL, id))contextWithTracks)(contextClass, create, tracks);
    if (!context) return NO;
    NSString *orderedURI = nil;
    if (usesStateRestrictions && playlist.length) {
        NSString *playlistID = [playlist substringFromIndex:@"spotify:playlist:".length];
        NSString *uri = [NSString stringWithFormat:@"spotify:trackset:Lyssna %@ %@", playlistID, NSUUID.UUID.UUIDString];
        if (writeObject(context, NSSelectorFromString(@"setURI:"), uri)) orderedURI = uri;
    }
    id options = [NSClassFromString(@"SPTPlayOptions") new];
    if (!options) return NO;
    if (rows.count > 1 || preserveOptions) {
        id override = [NSClassFromString(@"SPTPlayerOptionOverrides") new];
        id previous = preserveOptions ? readObject(controlledState(activePlayer), NSSelectorFromString(@"options")) : nil;
        BOOL shuffle = readFlag(previous, NSSelectorFromString(@"shufflingContext"), NO);
        if (!writeObject(override, NSSelectorFromString(@"setShufflingContext:"), @(shuffle))) return NO;
        if (previous) {
            BOOL repeatTrack = readFlag(previous, NSSelectorFromString(@"repeatingTrack"), NO);
            BOOL repeatContext = !repeatTrack && readFlag(previous, NSSelectorFromString(@"repeatingContext"), NO);
            if (!writeObject(override, NSSelectorFromString(@"setRepeatingTrack:"), @(repeatTrack)) ||
                !writeObject(override, NSSelectorFromString(@"setRepeatingContext:"), @(repeatContext))) return NO;
        }
        if (!writeObject(options, NSSelectorFromString(@"setPlayerOptionsOverride:"), override)) return NO;
    }
    if (index != 0 || preserveOptions) {
        SEL initSkip = NSSelectorFromString(@"initWithTrackIndex:");
        id skip = [NSClassFromString(@"SPTSkipToTrack") alloc];
        IMP initialize = checkedImplementation(skip, initSkip, "@@:@");
        if (!initialize) return NO;
        skip = ((PlaylistSkipInitializer)initialize)(skip, initSkip, @(index));
        if (preserveOptions &&
            (!writeObject(skip, NSSelectorFromString(@"setTrackUid:"), selectedUID) ||
             !writeObject(skip, NSSelectorFromString(@"setTrackUri:"), rows[(NSUInteger)index][@"uri"]))) return NO;
        if (!skip || !writeObject(options, NSSelectorFromString(@"setSkipTo:"), skip)) return NO;
    }
    if (!playHostContext(context, options)) return NO;
    if (orderedURI) {
        orderedContextURI = orderedURI;
        orderedPlaylistURI = playlist;
    }
    return YES;
}

static BOOL startDJPlaylist(NSString *uri) {
    if (!usesStateRestrictions || ![LyssnaSpotifyBridge isDJPlaylistURI:uri]) return NO;
    Class contextClass = NSClassFromString(@"SPTPlayerContext");
    SEL create = NSSelectorFromString(@"contextForURI:");
    IMP contextForURI = checkedImplementation(contextClass, create, "@@:@");
    if (!contextForURI) return NO;
    id context = ((id (*)(id, SEL, id))contextForURI)(contextClass, create, uri);
    return playHostContext(context, [NSClassFromString(@"SPTPlayOptions") new]);
}

static BOOL seekPlayback(double seconds) {
    if (narrationURI) return NO;
    if (usesStateRestrictions) {
        id player = activePlayer;
        id state = controlledState(player);
        SEL selector = NSSelectorFromString(@"seekTo:");
        IMP implementation = checkedImplementation(player, selector, "@@:d");
        if (!implementation || !isfinite(seconds) || !allowsAction(state, @"disallowSeeking")) return NO;
        double duration = readTime(state, NSSelectorFromString(@"duration"), 0);
        if (duration <= 0) return NO;
        ((id (*)(id, SEL, double))implementation)(player, selector, fmin(duration, fmax(0, seconds)));
        return YES;
    }
    id controller = authorizedController();
    if (!isfinite(seconds) || !readFlag(controller, NSSelectorFromString(@"seekingAllowed"), NO)) return NO;
    id state = readObject(activePlayer, NSSelectorFromString(@"state"));
    NSString *uri = stringValue(readObject(readObject(state, NSSelectorFromString(@"track")), NSSelectorFromString(@"URI")));
    if (![uri isEqualToString:currentTrack[@"uri"]]) return NO;
    double position = readTime(state, NSSelectorFromString(@"position"), NAN);
    if (!isfinite(position)) return NO;
    double delta = seconds - position;
    SEL selector = NSSelectorFromString(delta >= 0 ? @"seekForwardBySeconds:" : @"seekBackwardBySeconds:");
    IMP implementation = checkedImplementation(controller, selector, "v@:d");
    if (!implementation) return NO;
    ((void (*)(id, SEL, double))implementation)(controller, selector, fabs(delta));
    return YES;
}

static BOOL isDJContext(id state);

static BOOL advertisesDJSignal(id state, NSString *signal) {
    if (!state || !isDJContext(state)) return NO;
    id signals = readObject(state, NSSelectorFromString(@"signals"));
    return ([signals isKindOfClass:NSArray.class] || [signals isKindOfClass:NSSet.class]) &&
        [signals containsObject:signal];
}

static NSString *promptSession(id state) {
    if (!advertisesDJSignal(state, @"prompt")) return nil;
    NSString *session = stringValue(readObject(state, NSSelectorFromString(@"sessionID")));
    return session.length ? session : stringValue(readObject(state, NSSelectorFromString(@"contextURI")));
}

static BOOL sendDJSignal(id player, NSString *signal, NSString *parameters) {
    SEL selector = NSSelectorFromString(@"signal:parameters:options:loggingParams:");
    IMP implementation = checkedImplementation(player, selector, "@@:@@@@");
    if (!implementation) return NO;
    ((id (*)(id, SEL, id, id, id, id))implementation)(player, selector, signal, parameters, nil, nil);
    return YES;
}

static BOOL canCycleRepeat(id state, id options) {
    return options && [options conformsToProtocol:@protocol(NSCopying)] &&
        allowsAction(state, @"disallowTogglingRepeatContext") && allowsAction(state, @"disallowTogglingRepeatTrack");
}

static BOOL setPlaybackRepeatMode(NSString *mode) {
    id player = activePlayer;
    id state = controlledState(player);
    id options = readObject(state, NSSelectorFromString(@"options"));
    SEL selector = NSSelectorFromString(@"setOptions:");
    IMP implementation = checkedImplementation(player, selector, "@@:@");
    if (!implementation || !canCycleRepeat(state, options)) return NO;
    BOOL track = [mode isEqualToString:@"track"];
    BOOL context = track || [mode isEqualToString:@"context"];
    if (!context && ![mode isEqualToString:@"off"]) return NO;
    id changed = [options copy];
    if (!setFlag(changed, NSSelectorFromString(@"setRepeatingContext:"), context) ||
        !setFlag(changed, NSSelectorFromString(@"setRepeatingTrack:"), track)) return NO;
    ((id (*)(id, SEL, id))implementation)(player, selector, changed);
    return YES;
}

static BOOL changePlaybackOption(NSString *command) {
    id player = activePlayer;
    id state = controlledState(player);
    id options = readObject(state, NSSelectorFromString(@"options"));
    if (!options) return NO;
    if ([command isEqualToString:@"toggleShuffle"]) {
        SEL selector = NSSelectorFromString(@"setShufflingContext:");
        IMP implementation = checkedImplementation(player, selector, "@@:B");
        if (!implementation || !allowsAction(state, @"disallowTogglingShuffle")) return NO;
        BOOL shuffled = readFlag(options, NSSelectorFromString(@"shufflingContext"), NO);
        ((id (*)(id, SEL, BOOL))implementation)(player, selector, !shuffled);
        return YES;
    }

    BOOL context = readFlag(options, NSSelectorFromString(@"repeatingContext"), NO);
    BOOL track = readFlag(options, NSSelectorFromString(@"repeatingTrack"), NO);
    return setPlaybackRepeatMode(track ? @"off" : context ? @"track" : @"context");
}

static BOOL sendPlaybackCommand(NSString *name) {
    if ([name isEqualToString:@"jumpDJ"]) {
        id player = activePlayer;
        return advertisesDJSignal(controlledState(player), @"jump") && sendDJSignal(player, @"jump", nil);
    }
    if ([name isEqualToString:@"toggleShuffle"] || [name isEqualToString:@"cycleRepeat"]) return changePlaybackOption(name);
    if (usesStateRestrictions) {
        id player = activePlayer;
        id state = controlledState(player);
        NSString *method;
        NSString *restriction;
        if ([name isEqualToString:@"toggle"]) {
            BOOL paused = readFlag(state, NSSelectorFromString(@"isPaused"), YES);
            method = paused ? @"resume:" : @"pause:";
            restriction = paused ? @"disallowResuming" : @"disallowPausing";
        } else if ([name isEqualToString:@"next"]) {
            method = @"skipToNextTrackWithOptions:";
            restriction = @"disallowSkippingToNextTrack";
        } else if ([name isEqualToString:@"previous"]) {
            method = @"skipToPreviousTrackWithOptions:";
            restriction = @"disallowSkippingToPreviousTrack";
        } else return NO;
        SEL selector = NSSelectorFromString(method);
        IMP implementation = checkedImplementation(player, selector, "@@:@");
        if (!implementation || !allowsAction(state, restriction)) return NO;
        ((id (*)(id, SEL, id))implementation)(player, selector, nil);
        return YES;
    }
    id controller = authorizedController();
    if (!controller) return NO;

    if ([name isEqualToString:@"toggle"]) {
        BOOL paused = readFlag(controller, NSSelectorFromString(@"isPaused"), YES);
        SEL restriction = NSSelectorFromString(paused ? @"disallowResuming" : @"disallowPausing");
        if (readFlag(controller, restriction, YES)) return NO;
        return setFlag(controller, NSSelectorFromString(@"setPaused:"), !paused);
    }

    BOOL next = [name isEqualToString:@"next"];
    if ((!next && ![name isEqualToString:@"previous"]) ||
        !readFlag(controller, NSSelectorFromString(@"shouldEnableSkipControl"), NO) ||
        (next && !readFlag(controller, NSSelectorFromString(@"canSkipNext"), NO))) return NO;

    SEL restriction = NSSelectorFromString(next ? @"disallowSkippingToNextTrackWhileDragging:" : @"disallowSkippingToPreviousTrackWhileDragging:");
    IMP disallowed = checkedImplementation(controller, restriction, "B@:B");
    if (!disallowed || ((BOOL (*)(id, SEL, BOOL))disallowed)(controller, restriction, NO)) return NO;
    SEL selector = NSSelectorFromString(next ? @"skipToNextWhileDragging:" : @"skipToPreviousWhileDragging:");
    return setFlag(controller, selector, NO);
}

static void refreshCreatorPlayback(void);

static void bindPlayback(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        [LyssnaSpotifyBridge bindSeek:^BOOL(double time) { return seekPlayback(time); }
                              command:^BOOL(NSString *command) { return sendPlaybackCommand(command); }];
        [LyssnaSpotifyBridge bindCreatorPlaybackRefresh:^{ refreshCreatorPlayback(); }];
        [LyssnaSpotifyBridge bindRepeatMode:^BOOL(NSString *mode) { return setPlaybackRepeatMode(mode); }];
        [LyssnaSpotifyBridge bindPlaylistLoad:^BOOL(NSString *uri, void (^completion)(NSArray *)) {
            return fetchHostContent(uri, completion);
        } play:^BOOL(NSString *uri, NSArray *rows, NSInteger index, BOOL preserveOptions) {
            return validPlaylistURI(uri) && playOrderedTracks(rows, index, uri, preserveOptions);
        }];
        [LyssnaSpotifyBridge bindTrackPlayback:^BOOL(NSString *uri) {
            return validPlaylistTrackURI(uri) && playOrderedTracks(@[@{@"uri": uri}], 0, nil, NO);
        }];
        if (usesStateRestrictions) {
            [LyssnaSpotifyBridge bindTrackLibrary:^BOOL(NSString *uri, NSNumber *liked, void (^completion)(NSNumber *)) {
                return updateTrackLibrary(uri, liked, completion);
            }];
            [LyssnaSpotifyBridge bindRecordingSearch:^BOOL(NSString *query, void (^completion)(NSArray *)) {
                return searchSpotifyRecordings(query, completion);
            }];
            [LyssnaSpotifyBridge bindWrappedPlaylistLibrary:^BOOL(NSString *uri, BOOL save, void (^completion)(NSInteger)) {
                return updateWrappedPlaylistLibrary(uri, save, completion);
            }];
            [LyssnaSpotifyBridge bindDJPrompt:^BOOL(NSString *session, NSString *parameters) {
                id player = activePlayer;
                return session.length && parameters.length && [promptSession(controlledState(player)) isEqualToString:session] &&
                    sendDJSignal(player, @"prompt", parameters);
            } start:^BOOL(NSString *uri) {
                return startDJPlaylist(uri);
            }];
        }
    });
}

static BOOL isDJNarration(id track) {
    if (!track) return NO;
    if (readFlag(track, NSSelectorFromString(@"spt_isNarration"), NO)) return YES;
    NSString *provider = stringValue(readObject(track, NSSelectorFromString(@"provider")));
    if ([provider hasPrefix:@"narration"]) return YES;
    id fields = readObject(track, NSSelectorFromString(@"metadata"));
    if (![fields isKindOfClass:NSDictionary.class]) return NO;
    NSDictionary *metadata = fields;
    return [firstMetadata(metadata, @[@"is_narration"]).lowercaseString isEqualToString:@"true"] ||
        firstMetadata(metadata, @[@"narration.intro.ssml", @"narration.jump.ssml"]).length > 0;
}

static BOOL isDJContext(id state) {
    NSString *uri = stringValue(readObject(state, NSSelectorFromString(@"contextURI")));
    if (!uri.length) {
        id context = readObject(state, NSSelectorFromString(@"context"));
        uri = stringValue(readObject(context, NSSelectorFromString(@"URI")));
    }
    if ([uri isEqualToString:@"spotify:lexicon:your-dj"] || [uri hasPrefix:@"spotify:lexicon:your-dj-"]) return YES;
    if (uri && [LyssnaSpotifyBridge isDJPlaylistURI:uri]) return YES;
    id fields = readObject(state, NSSelectorFromString(@"contextMetadata"));
    return [fields isKindOfClass:NSDictionary.class] &&
        [firstMetadata(fields, @[@"lexicon_set_type"]) isEqualToString:@"your_dj"];
}

static double playbackStateRate(id state) {
    BOOL playing = readFlag(state, NSSelectorFromString(@"isPlaying"), NO);
    double speed = readTime(state, NSSelectorFromString(@"playbackSpeed"), 0);
    BOOL paused = readFlag(state, NSSelectorFromString(@"isPaused"), !playing && speed <= 0);
    BOOL loading = readFlag(state, NSSelectorFromString(@"isLoading"), NO);
    return paused || loading ? 0 : (speed > 0 ? speed : (playing ? 1 : 0));
}

static void refreshCreatorPlayback(void) {
    id state = readObject(activePlayer, NSSelectorFromString(@"state"));
    if (!state || ![state isKindOfClass:NSClassFromString(@"SPTPlayerState")]) {
        [LyssnaSpotifyBridge receiveCreatorPlayback:nil position:0 rate:0 playbackID:nil];
        return;
    }
    id track = readObject(state, NSSelectorFromString(@"track"));
    NSDictionary *song = isDJNarration(track) ? nil : trackPayload(track, readTime(state, NSSelectorFromString(@"duration"), 0));
    [LyssnaSpotifyBridge receiveCreatorPlayback:song
                                       position:readTime(state, NSSelectorFromString(@"position"), NAN)
                                           rate:playbackStateRate(state)
                                     playbackID:stringValue(readObject(state, NSSelectorFromString(@"playbackId")))];
}

static void publishPlayback(id state) {
    if (!state || ![state isKindOfClass:NSClassFromString(@"SPTPlayerState")]) return;
    id track = readObject(state, NSSelectorFromString(@"track"));
    double duration = readTime(state, NSSelectorFromString(@"duration"), 0);
    BOOL narrating = isDJNarration(track);
    narrationURI = narrating ? stringValue(readObject(track, NSSelectorFromString(@"URI"))) : nil;
    currentTrack = narrating ? nil : trackPayload(track, duration);
    double position = readTime(state, NSSelectorFromString(@"position"), NAN);
    double rate = playbackStateRate(state);
    currentTrackPlaying = rate > 0;

    NSMutableArray *queue = [NSMutableArray array];
    id upcoming = readObject(state, NSSelectorFromString(@"future"));
    if ([upcoming isKindOfClass:NSArray.class]) {
        NSUInteger remaining = 30;
        for (id item in upcoming) {
            if (!remaining--) break;
            NSDictionary *row = trackPayload(item, 0);
            if (row) [queue addObject:row];
        }
    }

    bindPlayback();
    NSMutableDictionary *context = [@{@"narrating": @(narrating), @"dj": @(narrating || isDJContext(state)),
                                      @"jump": @(advertisesDJSignal(state, @"jump"))} mutableCopy];
    if (usesStateRestrictions) setText(context, @"djPromptSession", promptSession(state));
    id options = readObject(state, NSSelectorFromString(@"options"));
    if (currentTrack && options) {
        BOOL repeatTrack = readFlag(options, NSSelectorFromString(@"repeatingTrack"), NO);
        BOOL repeatContext = readFlag(options, NSSelectorFromString(@"repeatingContext"), NO);
        context[@"repeat"] = repeatTrack ? @"track" : repeatContext ? @"context" : @"off";
        context[@"shuffle"] = @(readFlag(options, NSSelectorFromString(@"shufflingContext"), NO));
        context[@"canShuffle"] = @(allowsAction(state, @"disallowTogglingShuffle"));
        context[@"canRepeat"] = @(canCycleRepeat(state, options));
    }
    setText(context, @"playback", stringValue(readObject(state, NSSelectorFromString(@"playbackId"))));
    NSString *playlist = stringValue(readObject(state, NSSelectorFromString(@"contextURI")));
    if (orderedContextURI && [[playlist stringByRemovingPercentEncoding] isEqualToString:orderedContextURI]) {
        playlist = orderedPlaylistURI;
    }
    if (validPlaylistURI(playlist)) context[@"playlist"] = playlist;
    [LyssnaSpotifyBridge receiveTrack:currentTrack position:position rate:rate queue:queue context:context];
}

static void refreshPlayback(void) {
    publishPlayback(readObject(activePlayer, NSSelectorFromString(@"state")));
}

static void playerDidChange(id observer, SEL selector, id player, id state) {
    ((void (*)(id, SEL, id, id))originalStateChanged)(observer, selector, player, state);
    id canonical = underlyingPlayer(player) ?: underlyingPlayer(observer);
    if (!canonical) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        activePlayer = canonical;
        publishPlayback(state);
    });
}

static void subscriptionStateDidChange(id player, SEL selector, id subscription, id update) {
    ((void (*)(id, SEL, id, id))originalSubscriptionState)(player, selector, subscription, update);
    dispatch_async(dispatch_get_main_queue(), ^{
        // Other Esperanto players may exist for previews. Only refresh the
        // player already identified by Spotify's Now Playing controller.
        if (player == activePlayer) refreshPlayback();
    });
}

typedef id (*PlaybackInitializer)(__attribute__((ns_consumed)) id, SEL, id, id, id) __attribute__((ns_returns_retained));

static id capturePlayback(__attribute__((ns_consumed)) id object, SEL selector, id player, id tests, id client)
    __attribute__((ns_returns_retained)) {
    id controller = ((PlaybackInitializer)originalPlaybackInit)(object, selector, player, tests, client);
    id canonical = underlyingPlayer(player);
    if (controller && canonical) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (!playbackControllers) playbackControllers = [NSMapTable weakToWeakObjectsMapTable];
            [playbackControllers setObject:controller forKey:canonical];
            if (!activePlayer || activePlayer == canonical) {
                activePlayer = canonical;
                refreshPlayback();
            }
        });
    }
    return controller;
}

#pragma mark - Entry points

static char entryKey;
static char navigationEntryKey;
static char accessibilityEntryKey;

static void openLyssna(UIViewController *controller, BOOL settings) {
    if (!controller.viewIfLoaded.window) return;
    refreshPlayback();
    [LyssnaSpotifyBridge openSettings:settings from:controller];
}

static UIImage *entryImage(BOOL settings) {
    if (settings) return [UIImage systemImageNamed:@"slider.horizontal.3"];
    static UIImage *microphone;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSURL *url = [NSBundle.mainBundle URLForResource:@"Microphone" withExtension:@"png" subdirectory:@"LyssnaResources"];
        UIImage *art = url ? [UIImage imageWithContentsOfFile:url.path] : nil;
        if (!art) return;
        CGSize size = CGSizeMake(20, 20);
        UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:size];
        microphone = [[renderer imageWithActions:^(__unused UIGraphicsImageRendererContext *context) {
            [art drawInRect:(CGRect){CGPointZero, size}];
        }] imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
    });
    return microphone ?: [UIImage systemImageNamed:@"mic.fill"];
}

static UIAction *entryAction(UIViewController *controller, BOOL menu, BOOL bottom) {
    __weak UIViewController *source = controller;
    return [UIAction actionWithTitle:@""
                               image:nil
                          identifier:nil handler:^(__unused UIAction *action) {
        UIViewController *current = source;
        if (!current.viewIfLoaded.window) return;
        if (menu) {
            refreshPlayback();
            [LyssnaSpotifyBridge openMenuFrom:current atBottom:bottom];
        } else {
            openLyssna(current, NO);
        }
    }];
}

static UIButton *launcher(UIViewController *controller, BOOL settings) {
    UIButton *button = objc_getAssociatedObject(controller, &entryKey);
    if (button) return button;
    UIButtonConfiguration *style = [UIButtonConfiguration plainButtonConfiguration];
    if (settings) {
        style.background.backgroundColor = [UIColor colorWithWhite:0.16 alpha:1];
        style.background.cornerRadius = 8;
    }
    style.image = entryImage(settings);
    style.preferredSymbolConfigurationForImage = [UIImageSymbolConfiguration configurationWithPointSize:15 weight:UIImageSymbolWeightSemibold];
    style.title = settings ? @"Lyssna" : nil;
    style.imagePadding = 7;
    style.contentInsets = NSDirectionalEdgeInsetsMake(8, 12, 8, 12);
    style.baseForegroundColor = settings ? UIColor.whiteColor : [UIColor colorWithWhite:1 alpha:0.78];
    style.cornerStyle = UIButtonConfigurationCornerStyleFixed;
    button = [UIButton buttonWithConfiguration:style primaryAction:nil];
    [button addAction:entryAction(controller, settings, YES) forControlEvents:UIControlEventPrimaryActionTriggered];
    button.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    button.accessibilityIdentifier = settings ? @"Lyssna.Menu" : @"Lyssna.Lyrics";
    button.accessibilityLabel = settings ? @"Lyssna Menu" : @"Open Lyssna Lyrics";
    button.translatesAutoresizingMaskIntoConstraints = NO;
    [NSLayoutConstraint activateConstraints:@[
        [button.widthAnchor constraintGreaterThanOrEqualToConstant:44],
        [button.heightAnchor constraintGreaterThanOrEqualToConstant:44]
    ]];
    objc_setAssociatedObject(controller, &entryKey, button, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return button;
}

static UIStackView *footerStack(UIView *view) {
    NSMutableArray<UIView *> *pending = [NSMutableArray arrayWithArray:view.subviews];
    NSUInteger visited = 0;
    for (NSUInteger index = 0; index < pending.count && visited < 80; index++, visited++) {
        UIView *candidate = pending[index];
        if (candidate.hidden || candidate.alpha < 0.01) continue;
        if ([candidate isKindOfClass:UIStackView.class]) {
            UIStackView *stack = (UIStackView *)candidate;
            if (stack.axis == UILayoutConstraintAxisHorizontal && stack.arrangedSubviews.count >= 2) return stack;
        }
        [pending addObjectsFromArray:candidate.subviews];
    }
    return nil;
}

static BOOL playbackShortcutEnabled(NSString *key) {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    return ![defaults objectForKey:key] || [defaults boolForKey:key];
}

static UIAction *playbackShortcut(UIViewController *controller, NSString *shortcut, NSString *title, NSString *symbol) {
    __weak UIViewController *source = controller;
    return [UIAction actionWithTitle:title image:[UIImage systemImageNamed:symbol]
                          identifier:nil handler:^(__unused UIAction *action) {
        UIViewController *current = source;
        if (!current.viewIfLoaded.window) return;
        refreshPlayback();
        [LyssnaSpotifyBridge openPlaybackShortcut:shortcut from:current];
    }];
}

static void placeFooterEntry(UIViewController *controller) {
    UIView *view = controller.viewIfLoaded;
    if (!view.window) return;
    UIButton *existing = objc_getAssociatedObject(controller, &entryKey);
    if (!playbackShortcutEnabled(@"Lyssna.playbar.lyrics")) {
        if (!existing.hidden) existing.hidden = YES;
        return;
    }
    UIStackView *stack = footerStack(view);
    if (!stack) return;
    UIButton *button = launcher(controller, NO);
    if (button.hidden) button.hidden = NO;
    BOOL cinema = playbackShortcutEnabled(@"Lyssna.playbar.cinema");
    BOOL creator = playbackShortcutEnabled(@"Lyssna.playbar.creator") && currentTrack != nil;
    NSInteger state = 1 + (cinema ? 1 : 0) + (creator ? 2 : 0);
    if (button.tag != state) {
        button.tag = state;
        NSMutableArray<UIMenuElement *> *items = [NSMutableArray array];
        if (cinema) [items addObject:playbackShortcut(controller, @"cinema", @"Cinema lyrics", @"rectangle.inset.filled")];
        if (creator) [items addObject:playbackShortcut(controller, @"creator", @"TTML Creator", @"square.and.pencil")];
        button.menu = items.count ? [UIMenu menuWithChildren:items] : nil;
        button.showsMenuAsPrimaryAction = NO;
    }
    if (button.superview == stack) return;
    [button removeFromSuperview];
    [stack insertArrangedSubview:button atIndex:MAX(1, stack.arrangedSubviews.count - 1)];
}

static UIViewController *controllerAncestor(UIViewController *controller, NSString *name) {
    Class target = NSClassFromString(name);
    if (!target) return nil;
    for (UIViewController *candidate = controller; candidate; candidate = candidate.parentViewController) {
        if ([candidate isKindOfClass:target]) return candidate;
    }
    return nil;
}

static void addLyricsAccessibilityAction(UIViewController *controller) {
    UIView *view = controller.viewIfLoaded;
    if (!view.window) return;
    UIAccessibilityCustomAction *action = objc_getAssociatedObject(controller, &accessibilityEntryKey);
    if (!action) {
        __weak UIViewController *source = controller;
        action = [[UIAccessibilityCustomAction alloc] initWithName:@"Open Lyssna Lyrics"
            actionHandler:^BOOL(__unused UIAccessibilityCustomAction *entry) {
                openLyssna(source, NO);
                return YES;
            }];
        objc_setAssociatedObject(controller, &accessibilityEntryKey, action, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if ([view.accessibilityCustomActions containsObject:action]) return;
    view.accessibilityCustomActions = [(view.accessibilityCustomActions ?: @[]) arrayByAddingObject:action];
}

static void placeSettingsEntry(UIViewController *controller) {
    UIView *view = controller.viewIfLoaded;
    if (!view.window) return;
    UINavigationController *navigation = controller.navigationController;
    BOOL showsNav = navigation && !navigation.navigationBarHidden && navigation.topViewController == controller;
    if (showsNav) {
        UIBarButtonItem *item = objc_getAssociatedObject(controller, &navigationEntryKey);
        if (!item) {
            item = [[UIBarButtonItem alloc] initWithPrimaryAction:entryAction(controller, YES, NO)];
            item.image = entryImage(YES);
            if (@available(iOS 26.0, *)) item.hidesSharedBackground = YES;
            item.accessibilityLabel = @"Lyssna Menu";
            objc_setAssociatedObject(controller, &navigationEntryKey, item, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        if (![controller.navigationItem.rightBarButtonItems containsObject:item]) {
            controller.navigationItem.rightBarButtonItems =
                [(controller.navigationItem.rightBarButtonItems ?: @[]) arrayByAddingObject:item];
        }
        [objc_getAssociatedObject(controller, &entryKey) removeFromSuperview];
        return;
    }

    UIButton *button = launcher(controller, YES);
    if (button.superview == view) return;
    [view addSubview:button];
    [NSLayoutConstraint activateConstraints:@[
        [button.trailingAnchor constraintEqualToAnchor:view.safeAreaLayoutGuide.trailingAnchor constant:-16],
        [button.bottomAnchor constraintEqualToAnchor:view.safeAreaLayoutGuide.bottomAnchor constant:-12]
    ]];
}

#pragma mark - Declutter

static char visibilityKey;
static NSHashTable<UICollectionView *> *measuredLists;
static NSMapTable<UIView *, NSString *> *knownPanels;
static NSSet<NSString *> *hiddenItems;

@interface LyssnaVisibility : NSObject
@property CGFloat alpha;
@property BOOL interactive;
@property BOOL accessibilityHidden;
@end

@implementation LyssnaVisibility
@end

static NSSet<NSString *> *readDeclutter(void) {
    NSArray *items = [[NSUserDefaults standardUserDefaults] stringArrayForKey:@"Lyssna.declutter"];
    return [NSSet setWithArray:(items ?: @[@"homePromos", @"homePreviews", @"playerExtras", @"playerAssistant", @"searchPreviews"])];
}

static BOOL suppresses(NSString *item) {
    if (!hiddenItems) hiddenItems = readDeclutter();
    return item && [hiddenItems containsObject:item];
}

static void setSuppressed(UIView *view, BOOL suppress) {
    LyssnaVisibility *prior = objc_getAssociatedObject(view, &visibilityKey);
    if (suppress) {
        if (!prior) {
            prior = [LyssnaVisibility new];
            prior.alpha = view.alpha;
            prior.interactive = view.userInteractionEnabled;
            prior.accessibilityHidden = view.accessibilityElementsHidden;
            objc_setAssociatedObject(view, &visibilityKey, prior, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        view.alpha = 0;
        view.userInteractionEnabled = NO;
        view.accessibilityElementsHidden = YES;
    } else if (prior) {
        if (view.alpha == 0) view.alpha = prior.alpha;
        view.userInteractionEnabled = prior.interactive;
        view.accessibilityElementsHidden = prior.accessibilityHidden;
        objc_setAssociatedObject(view, &visibilityKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
}

static BOOL hasMarker(NSString *name, NSArray<NSString *> *markers) {
    for (NSString *marker in markers) if ([name containsString:marker]) return YES;
    return NO;
}

// Each rule starts with its preference key. An empty key keeps a matching
// surface visible and takes precedence over the rules following it.
static NSString *matchingClutter(UIView *root, NSArray<NSArray<NSString *> *> *rules) {
    NSUInteger winner = rules.count;
    NSMutableArray<UIView *> *pending = [NSMutableArray arrayWithObject:root];
    for (NSUInteger index = 0; winner > 0 && index < pending.count && index < 100; index++) {
        UIView *node = pending[index];
        NSString *type = NSStringFromClass(node.class);
        NSString *identifier = node.accessibilityIdentifier;
        for (NSUInteger ruleIndex = 0; ruleIndex < winner; ruleIndex++) {
            NSArray<NSString *> *rule = rules[ruleIndex];
            for (NSUInteger marker = 1; marker < rule.count; marker++) {
                if ([type containsString:rule[marker]] || [identifier containsString:rule[marker]]) {
                    winner = ruleIndex;
                    break;
                }
            }
        }
        if (pending.count < 100) [pending addObjectsFromArray:node.subviews];
    }
    NSString *item = winner < rules.count ? rules[winner].firstObject : nil;
    return item.length ? item : nil;
}

static NSString *clutterItem(UICollectionViewCell *cell) {
    UIView *content = cell.contentView.subviews.firstObject;
    if (!content) return nil;
    NSString *scope = NSStringFromClass(content.class);
    static NSArray<NSArray<NSString *> *> *home, *browse, *player;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        home = @[
            @[@"homePromos", @"Discovery_PromoElementImpl", @"Home_PromoElement"],
            @[@"", @"Discovery_DJElementKit", @"DJMDCView"],
            @[@"homeEpisodeShelves", @"ActionCardCarouselElement"],
            @[@"homePreviews", @"Discovery_PreviewElementImpl", @"MediumCardAnimatingLayout", @"WatchFeedCarouselEntryPointElement"]
        ];
        browse = @[@[@"searchPreviews", @"WatchFeedCarouselEntryPointElement", @"Discovery_PreviewElementImpl"]];
        player = @[
            @[@"playerStockLyrics", @"Lyrics_CardElementImpl"],
            @[@"playerAssistant", @"Martini_NPVCardProviderImpl"],
            @[@"playerArtistInfo", @"ArtistAbout", @"CreatorBiographyCard"],
            @[@"playerPromotions", @"VideoRecommendations_", @"OnTourEventCard", @"Merch_CardElementImpl"],
            @[@"playerExtras", @"RelatedContentRecommendations", @"ArtistRecommendation", @"MusicRecommendations"]
        ];
    });
    if ([scope containsString:@"Home_EvoPageImpl"] && [scope containsString:@"HomeStructure"]) {
        return matchingClutter(content, home);
    } else if ([scope containsString:@"Browse_BrowsePageImpl"] && [scope containsString:@"BrowseStructure"]) {
        return matchingClutter(content, browse);
    } else if ([scope containsString:@"NowPlaying_ScrollAPI"]) {
        return matchingClutter(content, player);
    }
    return nil;
}

static IMP originalFitCell;
static IMP originalApplyCell;
static IMP originalReuseCell;

static UICollectionViewLayoutAttributes *fitCell(UICollectionViewCell *cell, SEL selector, UICollectionViewLayoutAttributes *input) {
    UICollectionViewLayoutAttributes *result =
        ((id (*)(id, SEL, id))originalFitCell)(cell, selector, input);
    if (!result) return nil;
    NSString *item = clutterItem(cell);
    CGFloat height = result.size.height;
    if (suppresses(item)) {
        height = 0.25;
    } else if ([item isEqualToString:@"playerStockLyrics"]) {
        height = MAX(height, MIN(408, MAX(334, result.size.width * 0.81)));
    }
    if (height == result.size.height) return result;
    UICollectionViewLayoutAttributes *adjusted = [result copy];
    adjusted.size = CGSizeMake(result.size.width, height);
    return adjusted;
}

static void applyCell(UICollectionViewCell *cell, SEL selector, UICollectionViewLayoutAttributes *attributes) {
    ((void (*)(id, SEL, id))originalApplyCell)(cell, selector, attributes);
    NSString *item = clutterItem(cell);
    setSuppressed(cell, suppresses(item));
    if (!item) return;
    if (!measuredLists) measuredLists = [NSHashTable weakObjectsHashTable];
    for (UIView *parent = cell.superview; parent; parent = parent.superview) {
        if ([parent isKindOfClass:UICollectionView.class]) {
            [measuredLists addObject:(UICollectionView *)parent];
            break;
        }
    }
}

static void reuseCell(UICollectionViewCell *cell, SEL selector) {
    [LyssnaSpotifyBridge resetLyricsInCell:cell];
    setSuppressed(cell, NO);
    ((void (*)(id, SEL))originalReuseCell)(cell, selector);
}

static BOOL insidePlayer(UIView *view) {
    for (UIResponder *node = view.nextResponder; node; node = node.nextResponder) {
        if (hasMarker(NSStringFromClass(node.class), @[@"NowPlaying_ContentLayerPlatformImpl", @"NowPlaying_ScrollImpl", @"NowPlaying_ModesImpl"])) return YES;
    }
    return NO;
}

static NSURL *coverImageURL(NSString *artwork) {
    if ([artwork hasPrefix:@"spotify:image:"]) {
        NSString *identifier = [artwork substringFromIndex:@"spotify:image:".length];
        if (identifier.length != 40 || [identifier rangeOfCharacterFromSet:
                [NSCharacterSet characterSetWithCharactersInString:@"0123456789abcdefABCDEF"].invertedSet].location != NSNotFound) {
            return nil;
        }
        artwork = [@"https://i.scdn.co/image/" stringByAppendingString:identifier];
    }
    NSURL *url = artwork.length ? [NSURL URLWithString:artwork] : nil;
    if (![url.scheme isEqualToString:@"https"] || url.user || url.password || url.port) return nil;
    return [url.host isEqualToString:@"i.scdn.co"] || [url.host hasSuffix:@".spotifycdn.com"] ? url : nil;
}

static BOOL hasVisibleVideo(CALayer *layer, CALayer *fallback) {
    if (layer == fallback || layer.hidden || layer.opacity < 0.02) return NO;
    if ([layer isKindOfClass:AVPlayerLayer.class] && [(AVPlayerLayer *)layer isReadyForDisplay]) return YES;
    if ([layer isKindOfClass:AVSampleBufferDisplayLayer.class]) {
        AVSampleBufferDisplayLayer *video = (AVSampleBufferDisplayLayer *)layer;
        if (@available(iOS 17.4, *)) return video.isReadyForDisplay;
        return video.sampleBufferRenderer.status == AVQueuedSampleBufferRenderingStatusRendering;
    }
    for (CALayer *child in layer.sublayers) if (hasVisibleVideo(child, fallback)) return YES;
    return NO;
}

static BOOL hasVisibleCover(UIView *view, UIView *fallback) {
    if (view == fallback || view.hidden || view.alpha < 0.02) return NO;
    if ([view isKindOfClass:UIImageView.class] && [(UIImageView *)view image] &&
        view.bounds.size.width >= 120 && view.bounds.size.height >= 120) return YES;
    for (UIView *child in view.subviews) if (hasVisibleCover(child, fallback)) return YES;
    return NO;
}

static NSMapTable<UIViewController *, UIView *> *playerInformationViews;

static UIViewController *playerPageForView(UIView *view) {
    for (UIResponder *node = view; node; node = node.nextResponder) {
        if ([node isKindOfClass:UIViewController.class]) {
            UIViewController *page = controllerAncestor((UIViewController *)node, PlayerPage);
            if (page) return page;
        }
    }
    return nil;
}

static CGRect trackInformationFrame(UIView *information, UIView *player) {
    if (information.window != player.window || information.hidden || information.alpha <= 0.02) return CGRectNull;
    CGFloat maximumHeight = player.bounds.size.height * 0.45;
    NSMutableArray<UIView *> *pending = [NSMutableArray arrayWithObject:information];
    for (NSUInteger index = 0; index < pending.count && index < 48; index++) {
        UIView *view = pending[index];
        if (view.hidden || view.alpha <= 0.02) continue;
        CGFloat height = view.bounds.size.height;
        if ([view isKindOfClass:UIStackView.class] && height > 8 && height < maximumHeight) {
            return [view convertRect:view.bounds toView:player];
        }
        [pending addObjectsFromArray:view.subviews];
    }
    CGFloat height = information.bounds.size.height;
    return height > 8 && height < maximumHeight ? [information convertRect:information.bounds toView:player] : CGRectNull;
}

static CGRect artworkArea(UIView *content, BOOL canvasCell) {
    UIViewController *page = playerPageForView(content);
    UIView *player = page.viewIfLoaded;
    if (!player.window || player.window != content.window) return CGRectNull;
    CGRect visible = player.safeAreaLayoutGuide.layoutFrame;
    CGRect controls = trackInformationFrame([playerInformationViews objectForKey:page], player);
    if (CGRectIntersectsRect(visible, controls)) {
        visible.size.height = MAX(0, CGRectGetMinY(controls) - 14 - CGRectGetMinY(visible));
    } else if (canvasCell) {
        // Keep the fallback in the upper part of the player until its track information is laid out.
        visible.size.height *= 0.57;
    }
    if (canvasCell) {
        visible.origin.y += 48;
        visible.size.height = MAX(0, visible.size.height - 48);
    }
    CGRect lane = [player convertRect:visible toView:content];
    return CGRectIntersection(CGRectInset(content.bounds, 20, 8), lane);
}

static NSURL *playingCanvasURL(void) {
    if (suppresses(@"canvas")) return nil;
    NSString *address = currentTrack[@"canvas"];
    NSString *type = currentTrack[@"canvasType"];
    if (!address.length || (type.length && ![type.uppercaseString hasPrefix:@"VIDEO"])) return nil;
    NSURL *url = [NSURL URLWithString:address];
    if (![url.scheme isEqualToString:@"https"] || url.user || url.password || url.port) return nil;
    NSString *host = url.host;
    if (![host hasSuffix:@".scdn.co"] && ![host hasSuffix:@".spotifycdn.com"]) return nil;
    return url;
}

static BOOL playerHasCanvas(UIView *content, CALayer *fallback) {
    if (hasVisibleVideo(content.layer, fallback)) return YES;
    UIViewController *page = playerPageForView(content);
    if (!page) return NO;
    for (UIView *panel in knownPanels) {
        if ([[knownPanels objectForKey:panel] isEqualToString:@"canvas"] &&
            panel.window == content.window && playerPageForView(panel) == page &&
            hasVisibleVideo(panel.layer, fallback)) return YES;
    }
    return NO;
}

@interface LyssnaCoverFallback : UIImageView
@property (nonatomic) NSTimer *observation;
@property (nonatomic) NSURLSessionDataTask *request;
@property (nonatomic) NSURL *requestedURL;
@property (nonatomic) LyssnaArtworkPlayerView *canvas;
@property (nonatomic) BOOL canvasCell;
- (void)refresh;
@end

@implementation LyssnaCoverFallback
- (void)didMoveToWindow {
    [super didMoveToWindow];
    [self.observation invalidate];
    self.observation = nil;
    if (!self.window) {
        [self.request cancel];
        if (self.request) self.requestedURL = nil;
        self.request = nil;
        [self.canvas stop];
        return;
    }
    __weak LyssnaCoverFallback *weakSelf = self;
    self.observation = [NSTimer scheduledTimerWithTimeInterval:0.35 repeats:YES block:^(NSTimer *timer) {
        LyssnaCoverFallback *fallback = weakSelf;
        if (fallback) [fallback refresh];
        else [timer invalidate];
    }];
    [self refresh];
}

- (void)refresh {
    UIView *content = self.superview;
    if (!self.window || !content) return;
    CGRect area = artworkArea(content, self.canvasCell);
    CGFloat side = floor(MIN(CGRectGetWidth(area), CGRectGetHeight(area)));
    NSURL *url = coverImageURL(currentTrack[@"artwork"]);
    BOOL nativeVideo = playerHasCanvas(content, self.layer);
    BOOL nativeCover = hasVisibleCover(content, self);
    BOOL pauseArtwork = [NSUserDefaults.standardUserDefaults boolForKey:@"Lyssna.performance.pauseCoverArt"];
    NSURL *canvasURL = self.canvasCell && !nativeVideo && !pauseArtwork ? playingCanvasURL() : nil;
    self.hidden = CGRectIsNull(area) || side < 120 || nativeVideo || (!canvasURL && (nativeCover || !url));
    if (self.hidden) {
        [self.canvas stop];
        return;
    }

    // Center the fallback in the area above the track information, even for full-height Canvas cells.
    self.frame = CGRectMake(CGRectGetMidX(area) - side / 2, CGRectGetMidY(area) - side / 2, side, side);
    if (canvasURL) {
        if (!self.canvas) {
            self.canvas = [LyssnaArtworkPlayerView new];
            self.canvas.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
            self.canvas.frame = self.bounds;
            [self addSubview:self.canvas];
        }
        [self.canvas setArtworkURL:canvasURL];
        [self.canvas setPlaying:currentTrackPlaying && self.window.windowScene.activationState == UISceneActivationStateForegroundActive];
    } else {
        [self.canvas stop];
    }
    if (!url || nativeCover) {
        [self.request cancel];
        self.request = nil;
        self.requestedURL = nil;
        self.image = nil;
        return;
    }
    if ([url isEqual:self.requestedURL]) return;

    [self.request cancel];
    self.request = nil;
    self.requestedURL = url;
    static NSCache<NSURL *, UIImage *> *covers;
    static NSURLSession *session;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        covers = [NSCache new];
        covers.countLimit = 16;
        NSURLSessionConfiguration *configuration = NSURLSessionConfiguration.ephemeralSessionConfiguration;
        configuration.timeoutIntervalForResource = 15;
        session = [NSURLSession sessionWithConfiguration:configuration];
    });
    self.image = [covers objectForKey:url];
    if (self.image) return;
    __weak LyssnaCoverFallback *weakSelf = self;
    self.request = [session dataTaskWithURL:url completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        if (error || !coverImageURL(response.URL.absoluteString) || data.length > 4 * 1024 * 1024) return;
        UIImage *image = [UIImage imageWithData:data];
        if (!image) return;
        [covers setObject:image forKey:url];
        dispatch_async(dispatch_get_main_queue(), ^{
            LyssnaCoverFallback *fallback = weakSelf;
            if ([fallback.requestedURL isEqual:url]) {
                fallback.request = nil;
                fallback.image = image;
            }
        });
    }];
    [self.request resume];
}
@end

static void hookArtworkFallback(NSString *className, BOOL canvas) {
    Class cls = NSClassFromString(className);
    if (![cls isSubclassOfClass:UICollectionViewCell.class]) return;
    static char portraitKey;
    SEL selector = @selector(layoutSubviews);
    __block IMP original;
    IMP replacement = imp_implementationWithBlock(^(UICollectionViewCell *cell) {
        ((void (*)(id, SEL))original)(cell, selector);
        LyssnaCoverFallback *fallback = objc_getAssociatedObject(cell, &portraitKey);
        if (!cell.window || !insidePlayer(cell)) {
            [fallback removeFromSuperview];
            return;
        }
        if (!fallback) {
            fallback = [LyssnaCoverFallback new];
            fallback.canvasCell = canvas;
            fallback.contentMode = UIViewContentModeScaleAspectFit;
            fallback.layer.cornerRadius = 8;
            fallback.clipsToBounds = YES;
            fallback.userInteractionEnabled = NO;
            fallback.accessibilityElementsHidden = YES;
            objc_setAssociatedObject(cell, &portraitKey, fallback, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        if (fallback.superview != cell.contentView) [cell.contentView insertSubview:fallback atIndex:0];
        [fallback refresh];
    });
    if (!installMethod(cls, selector, "v@:", replacement, &original)) imp_removeBlock(replacement);
}

static BOOL inlineLyricsHost(UIView *view) {
    CGFloat height = view.bounds.size.height;
    if (height < 1 || height > 150) return NO;
    NSString *type = NSStringFromClass(view.class);
    if ([view.accessibilityIdentifier isEqualToString:@"mobile-nowplaying-lyrics"]) return YES;
    return [type isEqualToString:CanvasLyrics] || [type isEqualToString:InlineLyricsElement] ||
        [type isEqualToString:InlineLyricsLine];
}

static UIViewController *lyricsControllerForView(UIView *view) {
    UIViewController *page = playerPageForView(view);
    if (page) return page;
    for (UIResponder *node = view.nextResponder; node; node = node.nextResponder) {
        if ([node isKindOfClass:UIViewController.class] &&
            hasMarker(NSStringFromClass(node.class), @[@"NowPlaying_ContentLayerPlatformImpl", @"NowPlaying_ModesImpl"])) {
            return (UIViewController *)node;
        }
    }
    return nil;
}

static void replaceNativeLyrics(UIView *view, BOOL compact) {
    if (!view.window || !view.superview || view.bounds.size.width < 1 || view.bounds.size.height < 1) return;
    if (compact && !inlineLyricsHost(view)) return;
    UIViewController *controller = lyricsControllerForView(view);
    if (!controller) return;

    UIView *container = view.superview;
    for (UIView *parent = view.superview; parent && parent != controller.view; parent = parent.superview) {
        if (compact) {
            if ([NSStringFromClass(parent.class) isEqualToString:LyricsCard] || inlineLyricsHost(parent)) return;
            if (container.clipsToBounds && container.bounds.size.height < 76 && parent.bounds.size.height >= 76) container = parent;
        } else if ([parent isKindOfClass:UICollectionViewCell.class]) {
            UICollectionViewCell *cell = (UICollectionViewCell *)parent;
            if ([view isDescendantOfView:cell.contentView]) container = cell.contentView;
            break;
        }
    }
    [LyssnaSpotifyBridge replaceLyricsInView:view container:container fromController:controller compact:compact];
}

static void refreshInlineLyricsInView(UIView *root) {
    NSMutableArray<UIView *> *nodes = [NSMutableArray arrayWithObject:root];
    for (NSUInteger index = 0; index < nodes.count && index < 180; index++) {
        UIView *view = nodes[index];
        if (view.hidden) continue;
        if (inlineLyricsHost(view)) {
            replaceNativeLyrics(view, YES);
            continue;
        }
        if (view != root && [NSStringFromClass(view.class) isEqualToString:LyricsCard]) continue;
        [nodes addObjectsFromArray:view.subviews];
    }
}

static void hookNativeLyricsSurface(NSString *name, BOOL compact) {
    Class cls = NSClassFromString(name);
    if (![cls isSubclassOfClass:UIView.class]) return;

    void (^attach)(UIView *) = ^(UIView *view) {
        if (!view.window) return;
        if (compact && !inlineLyricsHost(view)) refreshInlineLyricsInView(view);
        else replaceNativeLyrics(view, compact);
    };
    SEL layout = @selector(layoutSubviews);
    SEL moved = @selector(didMoveToWindow);
    __block IMP originalLayout, originalMoved;
    IMP layoutHook = imp_implementationWithBlock(^(UIView *view) {
        ((void (*)(id, SEL))originalLayout)(view, layout);
        attach(view);
    });
    IMP movedHook = imp_implementationWithBlock(^(UIView *view) {
        ((void (*)(id, SEL))originalMoved)(view, moved);
        attach(view);
    });
    if (!installMethod(cls, layout, "v@:", layoutHook, &originalLayout)) imp_removeBlock(layoutHook);
    if (!installMethod(cls, moved, "v@:", movedHook, &originalMoved)) imp_removeBlock(movedHook);
}

static BOOL hookPanel(NSString *className, NSString *item, BOOL playerOnly) {
    Class cls = NSClassFromString(className);
    if (![cls isSubclassOfClass:UIView.class]) return NO;
    SEL selector = @selector(layoutSubviews);
    __block IMP original;
    IMP replacement = imp_implementationWithBlock(^(UIView *view) {
        ((void (*)(id, SEL))original)(view, selector);
        if (!view.window || (playerOnly && !insidePlayer(view))) {
            setSuppressed(view, NO);
            return;
        }
        if (!knownPanels) knownPanels = [NSMapTable weakToStrongObjectsMapTable];
        [knownPanels setObject:item forKey:view];
        setSuppressed(view, suppresses(item));
    });
    if (installMethod(cls, selector, "v@:", replacement, &original)) return YES;
    imp_removeBlock(replacement);
    return NO;
}

static void observeDeclutter(void) {
    // NotificationCenter can wait for an operation queue while posting.
    // Keep Spotify's defaults writes independent of main-thread layout.
    [NSNotificationCenter.defaultCenter addObserverForName:@"LyssnaDeclutterDidChange" object:nil
        queue:nil usingBlock:^(__unused NSNotification *notification) {
        dispatch_async(dispatch_get_main_queue(), ^{
            NSSet *updated = readDeclutter();
            if ([updated isEqualToSet:hiddenItems]) return;
            hiddenItems = updated;
            for (UICollectionView *list in measuredLists.allObjects) {
                [list.collectionViewLayout invalidateLayout];
                for (UICollectionViewCell *cell in list.visibleCells) setSuppressed(cell, suppresses(clutterItem(cell)));
            }
            for (UIView *panel in knownPanels) {
                [panel setNeedsLayout];
            }
        });
    }];
}

#pragma mark - Share links

static BOOL cleanLinks(void) {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    return [defaults objectForKey:@"Lyssna.cleanLinks"] == nil || [defaults boolForKey:@"Lyssna.cleanLinks"];
}

static NSURL *cleanURL(NSURL *url) {
    NSURLComponents *parts = [NSURLComponents componentsWithURL:url resolvingAgainstBaseURL:NO];
    if (![parts.host.lowercaseString isEqualToString:@"open.spotify.com"] ||
        ![@[@"https", @"http"] containsObject:parts.scheme.lowercaseString ?: @""]) return url;
    NSArray<NSURLQueryItem *> *items = parts.percentEncodedQueryItems;
    NSMutableArray<NSURLQueryItem *> *kept = [NSMutableArray arrayWithCapacity:items.count];
    for (NSURLQueryItem *item in items) {
        NSString *key = (item.name.stringByRemovingPercentEncoding ?: item.name).lowercaseString;
        if (![key isEqualToString:@"si"] && ![key hasPrefix:@"utm_"]) [kept addObject:item];
    }
    if (kept.count == items.count) return url;
    parts.percentEncodedQueryItems = kept.count ? kept : nil;
    return parts.URL ?: url;
}

static NSString *cleanText(NSString *string) {
    if ([string rangeOfString:@"open.spotify.com/" options:NSCaseInsensitiveSearch].location == NSNotFound) return string;
    static NSRegularExpression *pattern;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        pattern = [NSRegularExpression regularExpressionWithPattern:@"https?://open[.]spotify[.]com/[^\\s<>\"'()\\[\\]{}]+"
                                                             options:NSRegularExpressionCaseInsensitive error:NULL];
    });
    NSMutableString *updated = nil;
    for (NSTextCheckingResult *match in [[pattern matchesInString:string options:0 range:NSMakeRange(0, string.length)] reverseObjectEnumerator]) {
        NSRange range = match.range;
        NSCharacterSet *punctuation = [NSCharacterSet characterSetWithCharactersInString:@".,!?"];
        while (range.length && [punctuation characterIsMember:[string characterAtIndex:NSMaxRange(range) - 1]]) range.length--;
        NSString *original = [string substringWithRange:range];
        NSURL *url = [NSURL URLWithString:original];
        NSString *cleaned = url ? cleanURL(url).absoluteString : original;
        if ([cleaned isEqualToString:original]) continue;
        if (!updated) updated = [string mutableCopy];
        [updated replaceCharactersInRange:range withString:cleaned];
    }
    return updated ?: string;
}

static id cleanItem(id value) {
    if ([value isKindOfClass:NSString.class]) return cleanText(value);
    if ([value isKindOfClass:NSURL.class]) return cleanURL(value);
    return value;
}

static NSArray *cleanItems(NSArray *items, BOOL pasteboard) {
    NSMutableArray *updated = [NSMutableArray arrayWithCapacity:items.count];
    BOOL changed = NO;
    for (id item in items) {
        id cleaned = cleanItem(item);
        if (pasteboard && [item isKindOfClass:NSDictionary.class]) {
            NSDictionary *entry = item;
            NSMutableDictionary *replacement = nil;
            for (id key in entry) {
                id original = entry[key];
                id value = cleanItem(original);
                if (value == original) continue;
                if (!replacement) replacement = [entry mutableCopy];
                replacement[key] = value;
            }
            cleaned = replacement ?: item;
        }
        changed = changed || cleaned != item;
        [updated addObject:cleaned];
    }
    return changed ? updated : items;
}

static IMP originalPasteString;
static IMP originalPasteURL;
static IMP originalPasteItems;
static IMP originalShareInit;

static void pasteString(id board, SEL selector, NSString *string) {
    ((void (*)(id, SEL, id))originalPasteString)(board, selector, cleanLinks() && string ? cleanText(string) : string);
}

static void pasteURL(id board, SEL selector, NSURL *url) {
    ((void (*)(id, SEL, id))originalPasteURL)(board, selector, cleanLinks() && url ? cleanURL(url) : url);
}

static void pasteItems(id board, SEL selector, NSArray *items, NSDictionary *options) {
    ((void (*)(id, SEL, id, id))originalPasteItems)(board, selector, cleanLinks() ? cleanItems(items, YES) : items, options);
}

typedef id (*ShareInitializer)(__attribute__((ns_consumed)) id, SEL, id, id) __attribute__((ns_returns_retained));

@interface LyssnaShareCopy : UIActivity
@property (nonatomic, copy) NSString *key;
@property (nonatomic, copy) NSString *title;
@property (nonatomic, copy) NSString *symbol;
@property (nonatomic, copy) NSString *value;
- (instancetype)initWithKey:(NSString *)key title:(NSString *)title symbol:(NSString *)symbol value:(NSString *)value;
@end

@implementation LyssnaShareCopy
- (instancetype)initWithKey:(NSString *)key title:(NSString *)title symbol:(NSString *)symbol value:(NSString *)value {
    self = [super init];
    if (self) {
        _key = [key copy];
        _title = [title copy];
        _symbol = [symbol copy];
        _value = [value copy];
    }
    return self;
}
+ (UIActivityCategory)activityCategory { return UIActivityCategoryAction; }
- (UIActivityType)activityType { return [@"org.lyssna.copy." stringByAppendingString:self.key]; }
- (NSString *)activityTitle { return self.title; }
- (UIImage *)activityImage { return [UIImage systemImageNamed:self.symbol]; }
- (BOOL)canPerformWithActivityItems:(NSArray *)activityItems { return self.value.length > 0; }
- (void)performActivity {
    UIPasteboard.generalPasteboard.string = self.value;
    [self activityDidFinish:YES];
}
@end

static NSURL *spotifyShareTarget(NSArray *items) {
    static NSSet<NSString *> *kinds;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        kinds = [NSSet setWithArray:@[@"track", @"artist", @"album", @"playlist", @"show", @"episode", @"audiobook", @"user"]];
    });
    NSURL *target = nil;
    for (id item in items) {
        NSURL *url = nil;
        if ([item isKindOfClass:NSURL.class]) url = item;
        else if ([item isKindOfClass:NSString.class]) url = [NSURL URLWithString:item];
        if (![url.scheme.lowercaseString isEqualToString:@"https"] ||
            ![url.host.lowercaseString isEqualToString:@"open.spotify.com"] ||
            url.user || url.password || url.port) continue;
        NSArray<NSString *> *parts = url.pathComponents;
        if (parts.count < 3 || parts.count > 4) continue;
        NSString *kind = parts[parts.count - 2];
        NSString *identifier = parts.lastObject;
        if (![kinds containsObject:kind] || [identifier rangeOfString:@"^[A-Za-z0-9_-]{1,100}$" options:NSRegularExpressionSearch].location == NSNotFound) continue;
        if (![kind isEqualToString:@"user"] && identifier.length != 22) continue;
        if (parts.count == 4 && ![parts[1] hasPrefix:@"intl-"]) continue;
        NSURL *canonical = [NSURL URLWithString:[NSString stringWithFormat:@"https://open.spotify.com/%@/%@", kind, identifier]];
        if (target && ![target isEqual:canonical]) return nil;
        target = canonical;
    }
    return target;
}

static BOOL spotifyShareEnabled(void) {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    return ![defaults objectForKey:@"Lyssna.spotifyShareActions"] || [defaults boolForKey:@"Lyssna.spotifyShareActions"];
}

static NSString *spotifyEmbedCode(NSString *kind, NSString *identifier) {
    return [NSString stringWithFormat:@"<iframe src=\"https://open.spotify.com/embed/%@/%@\" width=\"100%%\" height=\"152\" allow=\"autoplay; clipboard-write; encrypted-media; fullscreen; picture-in-picture\" loading=\"lazy\"></iframe>", kind, identifier];
}

static NSArray<UIActivity *> *spotifyShareActivities(NSArray *items, NSArray *existing) {
    if (!spotifyShareEnabled()) return existing;
    NSURL *target = spotifyShareTarget(items);
    if (!target) return existing;

    NSMutableArray<UIActivity *> *activities = [existing mutableCopy] ?: [NSMutableArray array];
    [activities addObject:[[LyssnaShareCopy alloc] initWithKey:@"clean-link" title:@"Copy Clean Spotify Link"
                                                     symbol:@"link" value:target.absoluteString]];
    NSString *kind = target.pathComponents[1];
    NSString *identifier = target.lastPathComponent;
    if (![kind isEqualToString:@"user"]) {
        NSString *embed = spotifyEmbedCode(kind, identifier);
        [activities addObject:[[LyssnaShareCopy alloc] initWithKey:@"embed" title:@"Copy Spotify Embed Code" symbol:@"chevron.left.forwardslash.chevron.right" value:embed]];
    }
    if (![kind isEqualToString:@"track"]) return activities;

    [activities addObject:[[LyssnaShareCopy alloc] initWithKey:@"track-id" title:@"Copy Track ID" symbol:@"number" value:identifier]];
    NSDictionary *playing = NSThread.isMainThread ? currentTrack : nil;
    NSString *trackURI = [@"spotify:track:" stringByAppendingString:identifier];
    if ([playing[@"uri"] isEqualToString:trackURI]) {
        NSString *title = playing[@"title"];
        NSString *artist = playing[@"artist"];
        if (title.length && artist.length) {
            NSString *name = [NSString stringWithFormat:@"%@ - %@", title, artist];
            [activities addObject:[[LyssnaShareCopy alloc] initWithKey:@"song" title:@"Copy Song Name and Artist" symbol:@"music.note" value:name]];
        }
        NSString *isrc = [[playing[@"isrc"] stringByReplacingOccurrencesOfString:@"-" withString:@""] uppercaseString];
        if (isrc.length && [isrc rangeOfString:@"^[A-Z]{2}[A-Z0-9]{3}[0-9]{7}$" options:NSRegularExpressionSearch].location != NSNotFound) {
            [activities addObject:[[LyssnaShareCopy alloc] initWithKey:@"isrc" title:@"Copy ISRC" symbol:@"barcode" value:isrc]];
        }
    }
    return activities;
}

static id shareSheet(__attribute__((ns_consumed)) id object, SEL selector, NSArray *items, NSArray *activities)
    __attribute__((ns_returns_retained)) {
    return ((ShareInitializer)originalShareInit)(object, selector, cleanLinks() ? cleanItems(items, NO) : items,
                                                 spotifyShareActivities(items, activities));
}

typedef id (*NativeCopyActionInitializer)(__attribute__((ns_consumed)) id, SEL, NSString *, id, id, id,
                                         id (^)(void), BOOL, id) __attribute__((ns_returns_retained));

static void appendNativeTrackAction(NSMutableArray *actions, NSString *title, dispatch_block_t perform) {
    id object = [NSClassFromString(@"SPTShowEntityContextMenuAction") alloc];
    SEL selector = NSSelectorFromString(@"initWithTitle:icon:iconColor:accessoryIcon:action:dismissContextMenuBeforePerformingAction:logUBIBlock:");
    IMP initialize = checkedImplementation(object, selector, "@@:@@@@@B@");
    Class taskClass = NSClassFromString(@"SPTask");
    SEL completed = NSSelectorFromString(@"completedTask:");
    IMP complete = checkedImplementation(taskClass, completed, "@@:@");
    if (!initialize || !complete) return;
    id (^actionBlock)(void) = ^id{
        if (NSThread.isMainThread) perform();
        else dispatch_async(dispatch_get_main_queue(), perform);
        return ((id (*)(id, SEL, id))complete)(taskClass, completed, nil);
    };
    id action = ((NativeCopyActionInitializer)initialize)(object, selector, title, nil, nil, nil, actionBlock, YES, nil);
    if (action) [actions addObject:action];
}

static void appendNativeCopyAction(NSMutableArray *actions, NSString *title, NSString *value) {
    if (value.length) appendNativeTrackAction(actions, title, ^{ UIPasteboard.generalPasteboard.string = value; });
}

static NSArray *unavailableTrackCopyActions(NSArray *existing, id trackURI, NSString *title, id metadata, id artists) {
    if (!spotifyShareEnabled() || (existing && ![existing isKindOfClass:NSArray.class])) return existing;
    NSString *uri = stringValue(trackURI);
    if (![uri hasPrefix:@"spotify:track:"] || !validPlaylistTrackURI(uri)) return existing;
    NSString *identifier = [uri substringFromIndex:@"spotify:track:".length];
    NSMutableArray *actions = [existing mutableCopy] ?: [NSMutableArray array];
    appendNativeCopyAction(actions, @"Copy clean Spotify link", [@"https://open.spotify.com/track/" stringByAppendingString:identifier]);
    appendNativeCopyAction(actions, @"Copy Spotify embed code", spotifyEmbedCode(@"track", identifier));
    appendNativeCopyAction(actions, @"Copy track ID", identifier);
    id firstArtist = [artists isKindOfClass:NSArray.class] ? [artists firstObject] : nil;
    NSString *artist = stringValue(firstArtist) ?: stringValue(readObject(firstArtist, NSSelectorFromString(@"name")));
    if (title.length) {
        NSString *name = artist.length ? [NSString stringWithFormat:@"%@ · %@", title, artist] : title;
        appendNativeCopyAction(actions, artist.length ? @"Copy song and artist" : @"Copy song name", name);
    }
    if ([metadata isKindOfClass:NSDictionary.class]) {
        NSString *isrc = [[firstMetadata(metadata, @[@"isrc", @"ISRC"]) stringByReplacingOccurrencesOfString:@"-" withString:@""] uppercaseString];
        if (isrc.length == 12 && [isrc rangeOfString:@"^[A-Z]{2}[A-Z0-9]{3}[0-9]{7}$"
                                           options:NSRegularExpressionSearch].location != NSNotFound) {
            appendNativeCopyAction(actions, @"Copy ISRC", isrc);
        }
    }
    return actions.count > existing.count ? actions : existing;
}

static NSString *trackMenuPlaylist(id viewURI, id contextURI) {
    NSString *view = stringValue(viewURI);
    NSString *context = stringValue(contextURI);
    BOOL viewPlaylist = validPlaylistURI(view);
    BOOL contextPlaylist = validPlaylistURI(context);
    if (viewPlaylist && contextPlaylist && ![view isEqualToString:context]) return nil;
    return contextPlaylist ? context : (viewPlaylist ? view : nil);
}

static NSArray *addLocalPlaylistAction(NSArray *existing, id trackURI, id metadata, id viewURI, id contextURI) {
    if (existing && ![existing isKindOfClass:NSArray.class]) return existing;
    NSString *track = stringValue(trackURI);
    NSString *playlist = trackMenuPlaylist(viewURI, contextURI);
    if (!playlist || ![track hasPrefix:@"spotify:track:"] || !validPlaylistTrackURI(track)) return existing;
    if ([metadata isKindOfClass:NSDictionary.class]) {
        NSDictionary *fields = metadata;
        for (NSString *key in @[@"isBanned", @"is_banned", @"is19PlusOnly", @"is19PlusContent"]) {
            id value = fields[key];
            if ([value respondsToSelector:@selector(boolValue)] && [value boolValue]) return existing;
        }
    }
    NSMutableArray *actions = [existing mutableCopy] ?: [NSMutableArray array];
    appendNativeTrackAction(actions, @"Play verified local copy", ^{
        [LyssnaSpotifyBridge openLocalPlaylistTrack:track inPlaylist:playlist];
    });
    return actions.count > existing.count ? actions : existing;
}

static id playlistListenMetadata(id metadata, id metadataTitle, id viewURI, id contextURI, id formatType) {
    if (![metadata isKindOfClass:NSDictionary.class] ||
        (metadataTitle && ![metadataTitle isKindOfClass:NSString.class])) return metadataTitle;
    NSString *playlist = trackMenuPlaylist(viewURI, contextURI);
    if (!playlist) return metadataTitle;

    NSDictionary *track = metadata;
    NSString *format = stringValue(formatType) ?: stringValue(track[@"formatListType"]);
    BOOL hasListenFormat = format.length && format.length < 80 &&
        [format rangeOfString:@"^(wrapped-[0-9]{4}-|all-time-)"
                      options:NSRegularExpressionSearch].location != NSNotFound;
    if (![playlist isEqualToString:@"spotify:playlist:37i9dQZF1CKMFBxUbxRIAg"] && !hasListenFormat) return metadataTitle;

    id attributes = track[@"formatListAttributes"];
    NSDictionary *fields = [attributes isKindOfClass:NSDictionary.class] ? attributes : track;
    NSString *value = playlistListeningFields(fields)[@"playCount"];
    if (!value) return metadataTitle;
    long long count = value.longLongValue;

    NSNumberFormatter *formatter = [NSNumberFormatter new];
    formatter.numberStyle = NSNumberFormatterDecimalStyle;
    NSString *number = [formatter stringFromNumber:@(count)] ?: value;
    NSString *label = [NSString stringWithFormat:count == 1 ? @"%@ listen" : @"%@ listens", number];
    NSString *existing = metadataTitle;
    if (!existing.length) return label;
    if ([existing localizedCaseInsensitiveContainsString:label]) return existing;
    return [NSString stringWithFormat:@"%@ · %@", existing, label];
}

static NSArray *addPlaylistListeningNote(NSArray *existing, id metadata, id viewURI, id sourceURI) {
    if (![metadata isKindOfClass:NSDictionary.class] || (existing && ![existing isKindOfClass:NSArray.class])) return existing;
    NSString *playlist = trackMenuPlaylist(viewURI, sourceURI);
    if (!playlist) return existing;
    NSDictionary *track = metadata;
    if (!isAllTimeListenPlaylist(playlist, stringValue(track[@"formatListType"]))) return existing;
    id attributes = track[@"formatListAttributes"];
    NSString *note = playlistListeningFields([attributes isKindOfClass:NSDictionary.class] ? attributes : track)[@"recsplanation"];
    if (!note.length) return existing;
    NSMutableArray *actions = [existing mutableCopy] ?: [NSMutableArray array];
    appendNativeTrackAction(actions, @"Why this track?", ^{ [LyssnaSpotifyBridge showPlaylistListeningNote:note]; });
    return actions.count > existing.count ? actions : existing;
}

static void hookUnavailableTrackMenu(void) {
    Class cls = NSClassFromString(@"SPTContextMenuPresenterFactoryImplementation");
    SEL selector = NSSelectorFromString(@"contextMenuPresenterForTrackWithTrackURI:trackName:trackMetadata:playable:imageURL:artists:albumName:albumURI:viewURI:contextSourceURI:metadataTitle:logContext:options:actions:");
    typedef id (*TrackMenuFactory)(id, SEL, id, id, id, BOOL, id, id, id, id, id, id, id, id, id, id);
    __block IMP original;
    IMP replacement = imp_implementationWithBlock(^id(id object, id uri, id title, id metadata, BOOL playable,
                                                       id image, id artists, id album, id albumURI, id viewURI,
                                                       id sourceURI, id metadataTitle, id log, id options, id actions) {
        if (!playable) {
            actions = unavailableTrackCopyActions(actions, uri, stringValue(title), metadata, artists);
            actions = addLocalPlaylistAction(actions, uri, metadata, viewURI, sourceURI);
        }
        metadataTitle = playlistListenMetadata(metadata, metadataTitle, viewURI, sourceURI, nil);
        actions = addPlaylistListeningNote(actions, metadata, viewURI, sourceURI);
        return ((TrackMenuFactory)original)(object, selector, uri, title, metadata, playable, image, artists, album,
                                            albumURI, viewURI, sourceURI, metadataTitle, log, options, actions);
    });
    if (!installMethod(cls, selector, "@@:@@@B@@@@@@@@@@", replacement, &original)) imp_removeBlock(replacement);

    SEL richSelector = NSSelectorFromString(
        @"contextMenuPresenterForTrackWithTrackURL:trackName:trackMetadata:playable:imageURL:artists:albumName:"
         "albumURL:viewURL:contextSourceURL:formatListType:metadataTitle:logContextIphone:logContextIpad:options:extraTasks:");
    typedef id (*FormattedTrackMenuFactory)(id, SEL, id, id, id, BOOL, id, id, id, id, id, id, id, id, id, id, id, id);
    __block IMP originalRich;
    IMP formatted = imp_implementationWithBlock(^id(id object, id uri, id title, id metadata, BOOL playable,
                                                     id image, id artists, id album, id albumURI, id viewURI,
                                                     id sourceURI, id format, id metadataTitle, id phoneLog,
                                                     id tabletLog, id options, id tasks) {
        metadataTitle = playlistListenMetadata(metadata, metadataTitle, viewURI, sourceURI, format);
        return ((FormattedTrackMenuFactory)originalRich)(object, richSelector, uri, title, metadata, playable, image,
            artists, album, albumURI, viewURI, sourceURI, format, metadataTitle, phoneLog, tabletLog, options, tasks);
    });
    if (!installMethod(cls, richSelector, "@@:@@@B@@@@@@@@@@@@", formatted, &originalRich)) imp_removeBlock(formatted);
}

#pragma mark - Stock lyrics

static char lyricsBodyKey;
static const NSUInteger maximumLyricsBytes = 512 * 1024;

@interface LyssnaLyricsTransfer : NSObject
@property (nonatomic, weak) id delegate;
@property (nonatomic, strong) NSMutableData *bytes;
@property (nonatomic) BOOL finished;
@end

@implementation LyssnaLyricsTransfer
@end

static NSString *colorLyricsURI(NSURL *url) {
    NSString *host = url.host.lowercaseString;
    if (![url.scheme.lowercaseString isEqualToString:@"https"] ||
        ![host hasPrefix:@"spclient."] || ![host hasSuffix:@".spotify.com"]) return nil;
    NSArray<NSString *> *path = url.pathComponents;
    NSUInteger trackPart = path.count == 6 && [path[3] isEqualToString:@"download"] ? 4 : 3;
    if (path.count != trackPart + 2 || ![path[1] isEqualToString:@"color-lyrics"] ||
        ![path[2] isEqualToString:@"v2"] || ![path[trackPart] isEqualToString:@"track"]) return nil;
    NSString *track = path[trackPart + 1];
    if (track.length != 22 ||
        [track rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:@"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789"].invertedSet].location != NSNotFound) return nil;
    return [@"spotify:track:" stringByAppendingString:track];
}

static void captureLyricsBytes(id delegate, NSURLSessionDataTask *task, NSData *data) {
    if (![task.response isKindOfClass:NSHTTPURLResponse.class]) return;
    NSHTTPURLResponse *response = (NSHTTPURLResponse *)task.response;
    if (response.statusCode != 200 || !colorLyricsURI(response.URL) || !data.length) return;
    @synchronized (task) {
        LyssnaLyricsTransfer *transfer = objc_getAssociatedObject(task, &lyricsBodyKey);
        if (!transfer) {
            transfer = [LyssnaLyricsTransfer new];
            transfer.delegate = delegate;
            transfer.bytes = [NSMutableData data];
            objc_setAssociatedObject(task, &lyricsBodyKey, transfer, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        // Some delegate paths forward callbacks. The first receiver owns the task body.
        if (transfer.finished || transfer.delegate != delegate || !transfer.bytes) return;
        if (data.length > maximumLyricsBytes - transfer.bytes.length) {
            transfer.bytes = nil;
            return;
        }
        [transfer.bytes appendData:data];
    }
}

static void completeLyricsTask(id delegate, SEL selector, NSURLSession *session, NSURLSessionTask *task,
                              NSError *error, IMP original) {
    NSData *data = nil;
    NSString *uri = nil;
    BOOL restricted = NO;
    if (!error && [task.response isKindOfClass:NSHTTPURLResponse.class]) {
        NSHTTPURLResponse *response = (NSHTTPURLResponse *)task.response;
        uri = colorLyricsURI(response.URL);
        NSInteger status = response.statusCode;
        restricted = status == 401 || status == 403 || status == 451;
        if (status != 200 && !restricted) uri = nil;
    }
    if (uri || objc_getAssociatedObject(task, &lyricsBodyKey)) {
        @synchronized (task) {
            LyssnaLyricsTransfer *transfer = objc_getAssociatedObject(task, &lyricsBodyKey);
            if (!transfer && uri && restricted) {
                transfer = [LyssnaLyricsTransfer new];
                transfer.delegate = delegate;
                objc_setAssociatedObject(task, &lyricsBodyKey, transfer, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            }
            if (transfer && !transfer.finished && transfer.delegate == delegate) {
                transfer.finished = YES;
                if (uri && !restricted) data = [transfer.bytes copy];
                transfer.bytes = nil;
            } else {
                uri = nil;
            }
        }
    }
    ((void (*)(id, SEL, id, id, id))original)(delegate, selector, session, task, error);
    if (uri && (restricted || data.length)) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (restricted) [LyssnaSpotifyBridge invalidateLyricsForURI:uri];
            else [LyssnaSpotifyBridge receiveLyrics:data forURI:uri];
        });
    }
}

static BOOL hookLyricsTransport(NSString *className) {
    Class transport = NSClassFromString(className);
    SEL data = @selector(URLSession:dataTask:didReceiveData:);
    SEL finish = @selector(URLSession:task:didCompleteWithError:);
    if (!compatibleMethod(transport, data, "v@:@@@") || !compatibleMethod(transport, finish, "v@:@@@")) return NO;

    __block IMP originalFinish;
    IMP finishHook = imp_implementationWithBlock(^(id transport, NSURLSession *session, NSURLSessionTask *task, NSError *error) {
        completeLyricsTask(transport, finish, session, task, error, originalFinish);
    });
    if (!installMethod(transport, finish, "v@:@@@", finishHook, &originalFinish)) {
        imp_removeBlock(finishHook);
        return NO;
    }

    __block IMP originalData;
    IMP dataHook = imp_implementationWithBlock(^(id transport, NSURLSession *session, NSURLSessionDataTask *task, NSData *bytes) {
        captureLyricsBytes(transport, task, bytes);
        ((void (*)(id, SEL, id, id, id))originalData)(transport, data, session, task, bytes);
    });
    if (installMethod(transport, data, "v@:@@@", dataHook, &originalData)) return YES;
    imp_removeBlock(dataHook);
    return NO;
}

#pragma mark - Spotify Connect

static IMP originalConnectName;
static IMP originalConnectDeviceName;

static NSString *connectName(id object, SEL selector) {
    return [LyssnaConnectPublication displayName] ?: ((id (*)(id, SEL))originalConnectName)(object, selector);
}

static NSString *connectDeviceName(id object, SEL selector) {
    NSString *name = readFlag(object, NSSelectorFromString(@"isSelf"), NO) ? [LyssnaConnectPublication displayName] : nil;
    return name ?: ((id (*)(id, SEL))originalConnectDeviceName)(object, selector);
}

static void hookConnectPublication(void) {
    installMethod(NSClassFromString(@"SPTCoreFullAuthenticatedScopeConfiguration"),
                  NSSelectorFromString(@"deviceName"), "@@:", (IMP)connectName, &originalConnectName);
    installMethod(NSClassFromString(@"SPTGaiaConnectDevice"),
                  NSSelectorFromString(@"name"), "@@:", (IMP)connectDeviceName, &originalConnectDeviceName);

    Class sessionClass = object_getClass(NSURLSession.sharedSession);
    SEL data = @selector(dataTaskWithRequest:);
    SEL dataWithCompletion = @selector(dataTaskWithRequest:completionHandler:);
    SEL upload = @selector(uploadTaskWithRequest:fromData:);
    SEL uploadWithCompletion = @selector(uploadTaskWithRequest:fromData:completionHandler:);
    __block IMP originalData, originalDataWithCompletion, originalUpload, originalUploadWithCompletion;
    IMP dataHook = imp_implementationWithBlock(^id(NSURLSession *session, NSURLRequest *request) {
        LyssnaConnectPublication *updated = [LyssnaConnectPublication updateRequest:request uploadData:nil];
        return ((id (*)(id, SEL, id))originalData)(session, data, updated.request ?: request);
    });
    IMP dataCompletionHook = imp_implementationWithBlock(^id(NSURLSession *session, NSURLRequest *request, id completion) {
        LyssnaConnectPublication *updated = [LyssnaConnectPublication updateRequest:request uploadData:nil];
        return ((id (*)(id, SEL, id, id))originalDataWithCompletion)(session, dataWithCompletion, updated.request ?: request, completion);
    });
    IMP uploadHook = imp_implementationWithBlock(^id(NSURLSession *session, NSURLRequest *request, NSData *body) {
        LyssnaConnectPublication *updated = [LyssnaConnectPublication updateRequest:request uploadData:body];
        return ((id (*)(id, SEL, id, id))originalUpload)(session, upload, updated.request ?: request, updated.uploadData ?: body);
    });
    IMP uploadCompletionHook = imp_implementationWithBlock(^id(NSURLSession *session, NSURLRequest *request, NSData *body, id completion) {
        LyssnaConnectPublication *updated = [LyssnaConnectPublication updateRequest:request uploadData:body];
        return ((id (*)(id, SEL, id, id, id))originalUploadWithCompletion)(
            session, uploadWithCompletion, updated.request ?: request, updated.uploadData ?: body, completion);
    });
    if (!installMethod(sessionClass, data, "@@:@", dataHook, &originalData)) imp_removeBlock(dataHook);
    if (!installMethod(sessionClass, dataWithCompletion, "@@:@@", dataCompletionHook, &originalDataWithCompletion)) imp_removeBlock(dataCompletionHook);
    if (!installMethod(sessionClass, upload, "@@:@@", uploadHook, &originalUpload)) imp_removeBlock(uploadHook);
    if (!installMethod(sessionClass, uploadWithCompletion, "@@:@@@", uploadCompletionHook, &originalUploadWithCompletion)) imp_removeBlock(uploadCompletionHook);
}

#pragma mark - Launch

static void hookPlaylistReader(void) {
    Class cls = NSClassFromString(@"_TtC32ExternalIntegration_ServicesImpl50SPTExternalIntegrationContentServiceImplementation");
    SEL selector = NSSelectorFromString(@"provideContentController");
    __block IMP original;
    IMP replacement = imp_implementationWithBlock(^id(id object) {
        playlistContentService = object;
        return ((id (*)(id, SEL))original)(object, selector);
    });
    if (!installMethod(cls, selector, "@@:", replacement, &original)) imp_removeBlock(replacement);
    if (usesStateRestrictions) {
        SEL inject = NSSelectorFromString(@"_injectDependenciesWithProvider:");
        __block IMP originalInject;
        IMP afterInject = imp_implementationWithBlock(^(id object, id provider) {
            ((void (*)(id, SEL, id))originalInject)(object, inject, provider);
            playlistContentService = object;
        });
        if (!installMethod(cls, inject, "v@:@", afterInject, &originalInject)) imp_removeBlock(afterInject);
    }
}

static void hookRecordingSearch(void) {
    Class cls = NSClassFromString(@"_TtC32ExternalIntegration_ServicesImpl36ExternalIntegrationSearchServiceImpl");
    SEL selector = NSSelectorFromString(@"_injectDependenciesWithProvider:");
    __block IMP original;
    IMP replacement = imp_implementationWithBlock(^(id object, id provider) {
        ((void (*)(id, SEL, id))original)(object, selector, provider);
        recordingSearchService = object;
    });
    if (!installMethod(cls, selector, "v@:@", replacement, &original)) imp_removeBlock(replacement);
}

static void hookWrappedPlaylistLibrary(void) {
    Class cls = NSClassFromString(@"_TtC32ExternalIntegration_ServicesImpl53SPTExternalIntegrationCollectionServiceImplementation");
    SEL selector = NSSelectorFromString(@"_injectDependenciesWithProvider:");
    __block IMP original;
    IMP replacement = imp_implementationWithBlock(^(id object, id provider) {
        ((void (*)(id, SEL, id))original)(object, selector, provider);
        playlistLibraryService = object;
    });
    if (!installMethod(cls, selector, "v@:@", replacement, &original)) imp_removeBlock(replacement);
}

@interface LyssnaRandomSortRule : NSObject
@property (nonatomic, copy) NSString *playlistURI;
@end

@implementation LyssnaRandomSortRule
- (NSString *)title { return @"Random order"; }
- (NSString *)identifier { return @"lyssna.random-playlist"; }
- (BOOL)ascendingOrder { return YES; }
- (NSString *)disabledMessage { return nil; }
@end

static NSString *visiblePlaylistURI(UIViewController *controller) {
    for (NSUInteger depth = 0; controller && depth < 8; depth++) {
        NSString *uri = stringValue(readObject(controller, NSSelectorFromString(@"spt_pageURI")));
        if (validPlaylistURI(uri)) return uri;
        if ([controller isKindOfClass:UINavigationController.class]) {
            controller = ((UINavigationController *)controller).topViewController;
        } else if ([controller isKindOfClass:UITabBarController.class]) {
            controller = ((UITabBarController *)controller).selectedViewController;
        } else {
            NSArray<UIViewController *> *visibleChildren = [controller.childViewControllers filteredArrayUsingPredicate:
                [NSPredicate predicateWithBlock:^BOOL(UIViewController *child, __unused NSDictionary *bindings) {
                    return child.viewIfLoaded.window != nil && !child.viewIfLoaded.hidden;
                }]];
            controller = visibleChildren.count == 1 ? visibleChildren.firstObject : nil;
        }
    }
    return nil;
}

static void hookRandomPlaylistSort(void) {
    Class picker = NSClassFromString(@"SPTSortingFilteringPickerViewController");
    Class presenter = NSClassFromString(@"_TtC38ListUXPlatform_SortingPresentationImpl37PlaylistSortOptionsSheetPresenterImpl");
    Protocol *sortRule = NSProtocolFromString(@"SPTSortingFilteringSortRule");
    if (!picker || !presenter || !sortRule) return;
    class_addProtocol(LyssnaRandomSortRule.class, sortRule);

    SEL select = NSSelectorFromString(@"sortingFilteringViewModel:selectedSortRule:atIndexPath:");
    __block IMP originalSelect;
    IMP selection = imp_implementationWithBlock(^(UIViewController *controller, id model, id rule, NSIndexPath *index) {
        if (![rule isKindOfClass:LyssnaRandomSortRule.class]) {
            ((void (*)(id, SEL, id, id, id))originalSelect)(controller, select, model, rule, index);
            return;
        }
        UIWindow *window = controller.viewIfLoaded.window;
        NSString *uri = ((LyssnaRandomSortRule *)rule).playlistURI;
        [controller dismissViewControllerAnimated:YES completion:^{
            [LyssnaSpotifyBridge openRandomPlaylist:uri inWindow:window];
        }];
    });
    if (!installMethod(picker, select, "v@:@@@", selection, &originalSelect)) {
        imp_removeBlock(selection);
        return;
    }

    SEL appear = @selector(viewWillAppear:);
    __block IMP originalAppear;
    IMP afterAppear = imp_implementationWithBlock(^(UIViewController *controller, BOOL animated) {
        ((void (*)(id, SEL, BOOL))originalAppear)(controller, appear, animated);
        if (![readObject(controller, NSSelectorFromString(@"delegate")) isKindOfClass:presenter]) return;
        NSString *uri = visiblePlaylistURI(controller.presentingViewController);
        if (!uri) return;
        id model = readObject(controller, NSSelectorFromString(@"viewModel"));
        id rules = readObject(model, NSSelectorFromString(@"availableSortRules"));
        if (![rules isKindOfClass:NSArray.class] || ![rules count] || [rules count] > 20) return;
        for (id rule in rules) {
            if ([rule isKindOfClass:LyssnaRandomSortRule.class]) return;
        }
        LyssnaRandomSortRule *random = [LyssnaRandomSortRule new];
        random.playlistURI = uri;
        if (writeObject(model, NSSelectorFromString(@"setAvailableSortRules:"), [rules arrayByAddingObject:random])) {
            id table = readObject(controller, NSSelectorFromString(@"tableView"));
            if ([table isKindOfClass:UITableView.class]) [table reloadData];
        }
    });
    if (!installMethod(picker, appear, "v@:B", afterAppear, &originalAppear)) imp_removeBlock(afterAppear);
}

static void hookArtworkColors(void) {
    Class cls = NSClassFromString(@"SPTImageLoaderImplementation");
    SEL selector = NSSelectorFromString(@"dispatchSuccessCallbackWithImage:forURL:startTime:context:");
    __block IMP original;
    IMP replacement = imp_implementationWithBlock(^(id object, UIImage *image, id url, id start, id context) {
        ((void (*)(id, SEL, id, id, id, id))original)(object, selector, image, url, start, context);
        NSString *source = stringValue(url);
        if (![image isKindOfClass:UIImage.class]) return;
        if ([source hasPrefix:@"spotify:localfileimage:"] || [source hasPrefix:@"https://open.spotify.com/localfileimage/"] ||
            [source hasPrefix:@"spotify:local:"] || coverImageURL(source)) {
            dispatch_async(dispatch_get_main_queue(), ^{ [LyssnaSpotifyBridge receiveArtwork:image source:source]; });
        }
    });
    if (!installMethod(cls, selector, "v@:@@@@", replacement, &original)) imp_removeBlock(replacement);
}

static void hookHardwareKeyboard(void) {
    SEL selector = @selector(sendEvent:);
    __block IMP original;
    IMP replacement = imp_implementationWithBlock(^(UIApplication *application, UIEvent *event) {
        if ([NSThread isMainThread] && event.type == UIEventTypePresses && [event isKindOfClass:UIPressesEvent.class]) {
            UIPressesEvent *keyboardEvent = (UIPressesEvent *)event;
            [LyssnaSpotifyBridge receiveHardwareKeyboardEvent:keyboardEvent];
            NSSet<UIPress *> *presses = keyboardEvent.allPresses;
            UIPress *press = presses.count == 1 ? presses.anyObject : nil;
            UIKey *key = press.key;
            if (press.phase == UIPressPhaseBegan && key && !(key.modifierFlags & ~UIKeyModifierAlphaShift) &&
                [key.charactersIgnoringModifiers.lowercaseString isEqualToString:@"f"] &&
                [LyssnaSpotifyBridge openFullscreenFromHardwareKey]) return;
        }
        ((void (*)(id, SEL, UIEvent *))original)(application, selector, event);
    });
    if (!installMethod(UIApplication.class, selector, "v@:@", replacement, &original)) imp_removeBlock(replacement);
}

__attribute__((constructor))
static void installLyssna(void) {
    @autoreleasepool {
        NSBundle *bundle = NSBundle.mainBundle;
        id spotifyVersion = [bundle objectForInfoDictionaryKey:@"LyssnaSpotifyVersion"]
            ?: [bundle objectForInfoDictionaryKey:@"CFBundleShortVersionString"];
        id spotifyBuild = [bundle objectForInfoDictionaryKey:@"LyssnaSpotifyBundleVersion"]
            ?: [bundle objectForInfoDictionaryKey:@"CFBundleVersion"];
        if (![bundle.executableURL.lastPathComponent isEqualToString:@"Spotify"]) return;
        BOOL previousHost = [spotifyVersion isEqual:@"9.2.2"] && [spotifyBuild isEqual:@"920202587"];
        usesStateRestrictions = ([spotifyVersion isEqual:@"9.2.4"] && [spotifyBuild isEqual:@"920402656"])
            || ([spotifyVersion isEqual:@"9.2.6"] && [spotifyBuild isEqual:@"920602785"]);
        if (!previousHost && !usesStateRestrictions) return;
        hookStartupBranding();
        hookHardwareKeyboard();
        hookPlaylistReader();
        if (usesStateRestrictions) hookArtworkColors();
        if (usesStateRestrictions) {
            hookRecordingSearch();
            hookWrappedPlaylistLibrary();
            hookRandomPlaylistSort();
            hookLayout(@"_TtC34PlaylistCuration_AddToPlaylistImpl17ATPViewController", ^(UIViewController *controller) {
                [LyssnaSpotifyBridge installPlaylistPickerShortcuts:controller];
            });
        }

        BOOL state = installMethod(NSClassFromString(StatefulPlayer),
            NSSelectorFromString(@"player:stateDidChange:"), "v@:@@", (IMP)playerDidChange, &originalStateChanged);
        BOOL subscription = installMethod(NSClassFromString(@"SPTEsperantoPlayer"),
            NSSelectorFromString(@"globalPlayerSubscription:gotStateUpdate:"), "v@:@@",
            (IMP)subscriptionStateDidChange, &originalSubscriptionState);
        BOOL controls = usesStateRestrictions || installMethod(NSClassFromString(@"SPTNowPlayingPlaybackControllerImplementation"),
            NSSelectorFromString(@"initWithPlayer:testManager:inStreamClient:"), "@@:@@@", (IMP)capturePlayback, &originalPlaybackInit);
        BOOL footer = hookLayout(PlayerFooter, ^(UIViewController *controller) { placeFooterEntry(controller); });
        hookLayout(PlayerPage, ^(UIViewController *controller) {
            addLyricsAccessibilityAction(controller);
            if (controller.viewIfLoaded.window) refreshInlineLyricsInView(controller.view);
        });
        hookLayout(CompactPlayer, ^(UIViewController *controller) { addLyricsAccessibilityAction(controller); });
        hookLayout(PlayerInformation, ^(UIViewController *controller) {
            UIViewController *page = controllerAncestor(controller, PlayerPage);
            if (!page || !controller.viewIfLoaded.window) return;
            if (!playerInformationViews) playerInformationViews = [NSMapTable weakToWeakObjectsMapTable];
            [playerInformationViews setObject:controller.viewIfLoaded forKey:page];
        });
        BOOL settings = hookLayout(PreferencesPage, ^(UIViewController *controller) { placeSettingsEntry(controller); });
        hookLayout(ProfilePage, ^(UIViewController *controller) {
            if (!controllerAncestor(controller.parentViewController, PreferencesPage)) placeSettingsEntry(controller);
        });

        Class cell = NSClassFromString(ElementCell);
        installMethod(cell, @selector(preferredLayoutAttributesFittingAttributes:), "@@:@", (IMP)fitCell, &originalFitCell);
        installMethod(cell, @selector(applyLayoutAttributes:), "v@:@", (IMP)applyCell, &originalApplyCell);
        installMethod(cell, @selector(prepareForReuse), "v@:", (IMP)reuseCell, &originalReuseCell);
        hookPanel(@"_TtC14Home_PillUIKit14PillScrollView", @"homePills", NO);
        hookPanel(@"_TtC17Canvas_PlayerImpl16CanvasPlayerView", @"canvas", YES);
        hookArtworkFallback(@"_TtC17Canvas_CommonImpl20CanvasNowPlayingCell", YES);
        hookArtworkFallback(@"_TtC28NowPlaying_ContentLayersImpl16CoverArtCellImpl", NO);
        hookArtworkFallback(@"_TtC28NowPlaying_ContentLayersImpl22LegacyCoverArtCellImpl", NO);
        hookNativeLyricsSurface(LyricsCard, NO);
        hookNativeLyricsSurface(CanvasLyricsElement, YES);
        hookNativeLyricsSurface(CanvasLyrics, YES);
        hookNativeLyricsSurface(InlineLyricsElement, YES);
        hookNativeLyricsSurface(InlineLyricsLine, YES);
        hookPanel(@"_TtC27Martini_NPVCardProviderImpl18ChatEntryPointView", @"playerAssistant", YES);
        hookPanel(@"_TtC27Martini_NPVCardProviderImpl28ChatEntryPointBackgroundView", @"playerAssistant", YES);

        Class pasteboard = UIPasteboard.class;
        installMethod(pasteboard, @selector(setString:), "v@:@", (IMP)pasteString, &originalPasteString);
        installMethod(pasteboard, @selector(setURL:), "v@:@", (IMP)pasteURL, &originalPasteURL);
        installMethod(pasteboard, @selector(setItems:options:), "v@:@@", (IMP)pasteItems, &originalPasteItems);
        installMethod(UIActivityViewController.class, @selector(initWithActivityItems:applicationActivities:), "@@:@@", (IMP)shareSheet, &originalShareInit);
        if (usesStateRestrictions) hookUnavailableTrackMenu();

        BOOL loaderLyrics = hookLyricsTransport(@"SPTDataLoaderService");
        BOOL httpLyrics = hookLyricsTransport(@"_TtC26Connectivity_HttpClientKit20HttpClientURLSession");

        hookConnectPublication();
        dispatch_async(dispatch_get_main_queue(), ^{
            bindPlayback();
            observeDeclutter();
            [LyssnaConnectPublication observeRoute];
        });
        os_log_info(os_log_create("org.lyssna.spotify", "host"),
                    "Spotify %{public}@ hooks state=%{public}d subscription=%{public}d controls=%{public}d footer=%{public}d settings=%{public}d loaderLyrics=%{public}d httpLyrics=%{public}d",
                    spotifyVersion, state, subscription, controls, footer, settings, loaderLyrics, httpLyrics);
    }
}
