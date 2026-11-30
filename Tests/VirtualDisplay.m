// Creates a virtual second display for the multi-display tests and keeps it
// until this process ends (stdin closes or SIGTERM). Prints its display id.
//
//   VirtualDisplay <width> <height>
#import <AppKit/AppKit.h>
#import <objc/message.h>

static id make(NSString *name) { return [[NSClassFromString(name) alloc] init]; }

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        unsigned width = argc > 2 ? (unsigned)atoi(argv[1]) : 1920, height = argc > 2 ? (unsigned)atoi(argv[2]) : 1080;
        id descriptor = make(@"CGVirtualDisplayDescriptor");
        if (!descriptor) { fprintf(stderr, "CGVirtualDisplay is unavailable\n"); return 1; }
        [descriptor setValue:dispatch_get_main_queue() forKey:@"queue"];
        // A fixed identity, so macOS reuses one display record and colour profile.
        [descriptor setValue:@"Enclosure Bar Test Display" forKey:@"name"];
        [descriptor setValue:@(width) forKey:@"maxPixelsWide"];
        [descriptor setValue:@(height) forKey:@"maxPixelsHigh"];
        [descriptor setValue:[NSValue valueWithSize:NSMakeSize(width * 0.26, height * 0.26)] forKey:@"sizeInMillimeters"];
        [descriptor setValue:@(0xEB01) forKey:@"productID"];
        [descriptor setValue:@(0xEB00) forKey:@"vendorID"];
        [descriptor setValue:@(1) forKey:@"serialNum"];

        id display = ((id (*)(id, SEL, id))objc_msgSend)([NSClassFromString(@"CGVirtualDisplay") alloc], NSSelectorFromString(@"initWithDescriptor:"), descriptor);
        if (!display) { fprintf(stderr, "could not create the display\n"); return 1; }
        id mode = ((id (*)(id, SEL, unsigned, unsigned, double))objc_msgSend)([NSClassFromString(@"CGVirtualDisplayMode") alloc],
            NSSelectorFromString(@"initWithWidth:height:refreshRate:"), width, height, 60.0);
        id settings = make(@"CGVirtualDisplaySettings");
        [settings setValue:@[mode] forKey:@"modes"];
        [settings setValue:@0 forKey:@"hiDPI"];
        if (!((BOOL (*)(id, SEL, id))objc_msgSend)(display, NSSelectorFromString(@"applySettings:"), settings)) {
            fprintf(stderr, "could not apply the display mode\n");
            return 1;
        }
        printf("%u\n", [[display valueForKey:@"displayID"] unsignedIntValue]);
        fflush(stdout);

        dispatch_source_t term = dispatch_source_create(DISPATCH_SOURCE_TYPE_SIGNAL, SIGTERM, 0, dispatch_get_main_queue());
        signal(SIGTERM, SIG_IGN);
        dispatch_source_set_event_handler(term, ^{ exit(0); });
        dispatch_resume(term);
        dispatch_async(dispatch_get_global_queue(0, 0), ^{
            char buffer[64];
            while (fgets(buffer, sizeof buffer, stdin)) {}
            exit(0);
        });
        (void)display;
        dispatch_main();
    }
}
