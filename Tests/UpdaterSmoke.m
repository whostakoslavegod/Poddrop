// Test executable only. This driver is never linked into Poddrop.
#import <AppKit/AppKit.h>
#import <Sparkle/Sparkle.h>

static void finish(NSString *status) {
    NSURL *directory = NSBundle.mainBundle.bundleURL.URLByDeletingLastPathComponent;
    NSURL *result = [directory URLByAppendingPathComponent:@"result"];
    [status writeToURL:result atomically:YES encoding:NSUTF8StringEncoding error:nil];
    exit([status isEqual:@"restarted"] ? 0 : 1);
}

@interface Fixture : NSObject <NSApplicationDelegate, SPUUserDriver>
@property (strong) SPUUpdater *updater;
@end

@implementation Fixture
- (void)applicationDidFinishLaunching:(NSNotification *)note {
    NSBundle *app = NSBundle.mainBundle;
    NSURL *feed = [NSURL URLWithString:app.infoDictionary[@"SUFeedURL"]];
    if (![app.bundleIdentifier hasPrefix:@"local.poddrop.updatefixture."] ||
        ![feed.host isEqual:@"127.0.0.1"] || !feed.port || ![feed.path isEqual:@"/appcast.xml"]) {
        exit(2);
    }
    if ([app.infoDictionary[@"CFBundleVersion"] isEqual:@"2"]) finish(@"restarted");
    self.updater = [[SPUUpdater alloc] initWithHostBundle:app applicationBundle:app userDriver:self delegate:nil];
    NSError *error = nil;
    if (![self.updater startUpdater:&error]) finish(error.description);
    [self.updater checkForUpdates];
}
- (void)showUpdateFoundWithAppcastItem:(SUAppcastItem *)item state:(SPUUserUpdateState *)state reply:(void (^)(SPUUserUpdateChoice))reply {
    NSString *expected = [NSBundle.mainBundle.infoDictionary[@"SUFeedURL"] stringByReplacingOccurrencesOfString:@"appcast.xml" withString:@"fixture.zip"];
    if (![item.versionString isEqual:@"2"] || ![item.fileURL.absoluteString isEqual:expected]) finish(@"Unexpected update");
    reply(SPUUserUpdateChoiceInstall);
}
- (void)showReadyToInstallAndRelaunch:(void (^)(SPUUserUpdateChoice))reply { reply(SPUUserUpdateChoiceInstall); }
- (void)showUpdatePermissionRequest:(SPUUpdatePermissionRequest *)request reply:(void (^)(SUUpdatePermissionResponse *))reply { finish(@"Unexpected prompt"); }
- (void)showUpdateNotFoundWithError:(NSError *)error acknowledgement:(void (^)(void))ack { finish(error.description); }
- (void)showUpdaterError:(NSError *)error acknowledgement:(void (^)(void))ack { finish(error.description); }
- (void)showUserInitiatedUpdateCheckWithCancellation:(void (^)(void))cancel {}
- (void)showDownloadInitiatedWithCancellation:(void (^)(void))cancel {}
- (void)showDownloadDidReceiveExpectedContentLength:(uint64_t)length {}
- (void)showDownloadDidReceiveDataOfLength:(uint64_t)length {}
- (void)showDownloadDidStartExtractingUpdate {}
- (void)showExtractionReceivedProgress:(double)progress {}
- (void)showUpdateReleaseNotesWithDownloadData:(SPUDownloadData *)data {}
- (void)showUpdateReleaseNotesFailedToDownloadWithError:(NSError *)error { finish(error.description); }
- (void)showInstallingUpdateWithApplicationTerminated:(BOOL)terminated retryTerminatingApplication:(void (^)(void))retry {}
- (void)showUpdateInstalledAndRelaunched:(BOOL)restarted acknowledgement:(void (^)(void))ack { ack(); }
- (void)dismissUpdateInstallation {}
@end

int main(void) {
    @autoreleasepool {
        NSApplication *app = NSApplication.sharedApplication;
        Fixture *driver __attribute__((objc_precise_lifetime)) = [Fixture new];
        app.delegate = driver;
        [app run];
    }
    return 0;
}
