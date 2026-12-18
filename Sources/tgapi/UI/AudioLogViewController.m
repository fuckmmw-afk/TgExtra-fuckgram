#import "AudioLogViewController.h"

@implementation FGAudioLogViewController {
    UITextView *_textView;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"Audio log";
    self.view.backgroundColor = UIColor.systemBackgroundColor;

    _textView = [[UITextView alloc] initWithFrame:self.view.bounds];
    _textView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    _textView.editable = NO;
    _textView.font = [UIFont monospacedSystemFontOfSize:11 weight:UIFontWeightRegular];
    _textView.textContainerInset = UIEdgeInsetsMake(12, 8, 12, 8);
    [self.view addSubview:_textView];

    self.navigationItem.leftBarButtonItem =
        [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemClose target:self action:@selector(close)];
    self.navigationItem.rightBarButtonItems = @[
        [[UIBarButtonItem alloc] initWithTitle:@"Copy" style:UIBarButtonItemStyleDone target:self action:@selector(copyLog)],
        [[UIBarButtonItem alloc] initWithTitle:@"Clear" style:UIBarButtonItemStylePlain target:self action:@selector(clearLog)],
        [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemRefresh target:self action:@selector(reload)],
    ];
    [self reload];
}

- (void)reload {
    NSString *text = FGAudioLogText();
    _textView.text = text.length ? text :
        @"Empty. Turn on \"Use iPhone mic\" or \"Never stop music\", record a voice or video message with headphones on, then come back here.";
    if (text.length) [_textView scrollRangeToVisible:NSMakeRange(text.length - 1, 1)];
}

- (void)copyLog {
    UIPasteboard.generalPasteboard.string = FGAudioLogText();
    self.navigationItem.rightBarButtonItems.firstObject.title = @"Copied";
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        self.navigationItem.rightBarButtonItems.firstObject.title = @"Copy";
    });
}

- (void)clearLog {
    FGAudioLogClear();
    [self reload];
}

- (void)close {
    [self dismissViewControllerAnimated:YES completion:nil];
}

@end
