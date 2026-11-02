#import <UIKit/UIKit.h>
#import <Foundation/Foundation.h>
#import "Icons.h"
#import "Headers.h"
#import "TGExtraFeatures.h"
#import "FuckgramHeaderImage.h"
#import "../Network/FGNetwork.h"

#define TGLoc(key) [TGExtraLocalization localizedStringForKey:(key)]

// Mock message with reactions, drawn the way Telegram lays out a reaction
// button: icon on the left, count from 36pt. The halo comes from the same
// code path as the live glow, so the sliders preview the real result.
@interface TGGlowPreviewView : UIView
- (void)updateWithSize:(double)size brightness:(double)brightness enabled:(BOOL)enabled;
@end

@implementation TGGlowPreviewView {
    CAGradientLayer *_wallpaper;
    UIView *_bubble;
    UILabel *_message;
    NSArray<UIView *> *_pills;
    NSArray<UIImageView *> *_halos;
    NSArray<UIImageView *> *_icons;
    NSArray<UILabel *> *_counts;
    NSArray<UIImage *> *_emojiImages;
    NSArray<NSNumber *> *_padFractions;
    BOOL _enabled;
}

static const CGFloat kPreviewIconSide = 22.0;
static const CGFloat kPreviewPillHeight = 30.0;

- (instancetype)initWithFrame:(CGRect)frame {
    if ((self = [super initWithFrame:frame])) {
        self.clipsToBounds = YES;
        self.layer.cornerRadius = 12.0;
        _wallpaper = [CAGradientLayer layer];
        _wallpaper.colors = @[(id)[UIColor colorWithRed:0.80 green:0.86 blue:0.96 alpha:1].CGColor,
                              (id)[UIColor colorWithRed:0.86 green:0.80 blue:0.94 alpha:1].CGColor];
        _wallpaper.startPoint = CGPointMake(0, 0);
        _wallpaper.endPoint = CGPointMake(1, 1);
        [self.layer addSublayer:_wallpaper];

        _bubble = [UIView new];
        _bubble.backgroundColor = UIColor.whiteColor;
        _bubble.layer.cornerRadius = 16.0;
        [self addSubview:_bubble];
        _message = [UILabel new];
        _message.text = @"Reaction glow preview";
        _message.font = [UIFont systemFontOfSize:16];
        _message.textColor = UIColor.blackColor;
        [_bubble addSubview:_message];

        NSArray *emojis = @[@"\U0001F44D", @"\u2764\uFE0F", @"\U0001F525", @"\U0001F389"];
        NSArray *counts = @[@"24", @"8", @"3", @"1"];
        NSMutableArray *pills = [NSMutableArray array], *halos = [NSMutableArray array];
        NSMutableArray *icons = [NSMutableArray array], *labels = [NSMutableArray array];
        NSMutableArray *images = [NSMutableArray array];
        UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc]
            initWithSize:CGSizeMake(kPreviewIconSide, kPreviewIconSide)];
        for (NSUInteger i = 0; i < emojis.count; ++i) {
            UIImage *image = [renderer imageWithActions:^(__unused UIGraphicsImageRendererContext *context) {
                NSDictionary *attributes = @{NSFontAttributeName: [UIFont systemFontOfSize:kPreviewIconSide * 0.82]};
                CGSize textSize = [emojis[i] sizeWithAttributes:attributes];
                [emojis[i] drawAtPoint:CGPointMake((kPreviewIconSide - textSize.width) / 2,
                    (kPreviewIconSide - textSize.height) / 2) withAttributes:attributes];
            }];
            [images addObject:image];
            UIView *pill = [UIView new];
            pill.layer.cornerRadius = kPreviewPillHeight / 2;
            pill.backgroundColor = [UIColor.systemBlueColor colorWithAlphaComponent:0.12];
            UIImageView *halo = [UIImageView new];
            UIImageView *icon = [[UIImageView alloc] initWithImage:image];
            UILabel *label = [UILabel new];
            label.text = counts[i];
            label.font = [UIFont systemFontOfSize:11 weight:UIFontWeightMedium];
            label.textColor = UIColor.systemBlueColor;
            [_bubble addSubview:pill];
            [_bubble addSubview:halo];
            [_bubble addSubview:icon];
            [_bubble addSubview:label];
            [pills addObject:pill]; [halos addObject:halo];
            [icons addObject:icon]; [labels addObject:label];
        }
        _pills = pills; _halos = halos; _icons = icons; _counts = labels; _emojiImages = images;
    }
    return self;
}

- (void)updateWithSize:(double)size brightness:(double)brightness enabled:(BOOL)enabled {
    _enabled = enabled;
    NSMutableArray *pads = [NSMutableArray array];
    for (NSUInteger i = 0; i < _emojiImages.count; ++i) {
        double pad = 0;
        UIImage *halo = enabled ? TGExtraReactionGlowImage(_emojiImages[i], size, brightness, &pad) : nil;
        _halos[i].image = halo;
        _halos[i].hidden = !halo;
        _pills[i].hidden = enabled;
        [pads addObject:@(pad)];
    }
    _padFractions = pads;
    [self setNeedsLayout];
}

- (void)layoutSubviews {
    [super layoutSubviews];
    _wallpaper.frame = self.bounds;
    CGFloat inset = 10.0, padding = 10.0;
    _bubble.frame = CGRectMake(inset, inset, self.bounds.size.width - inset * 2,
                               self.bounds.size.height - inset * 2);
    _message.frame = CGRectMake(padding + 2, padding, _bubble.bounds.size.width - padding * 2, 22);
    CGFloat x = padding, y = _bubble.bounds.size.height - padding - kPreviewPillHeight;
    for (NSUInteger i = 0; i < _icons.count; ++i) {
        [_counts[i] sizeToFit];
        CGFloat width = 36.0 + _counts[i].bounds.size.width + 10.0;
        _pills[i].frame = CGRectMake(x, y, width, kPreviewPillHeight);
        CGRect iconFrame = CGRectMake(x + 8.0, y + (kPreviewPillHeight - kPreviewIconSide) / 2,
                                      kPreviewIconSide, kPreviewIconSide);
        _icons[i].frame = iconFrame;
        CGFloat pad = kPreviewIconSide * _padFractions[i].doubleValue;
        _halos[i].frame = CGRectInset(iconFrame, -pad, -pad);
        _counts[i].frame = CGRectMake(x + 36.0, y + (kPreviewPillHeight - _counts[i].bounds.size.height) / 2,
                                      _counts[i].bounds.size.width, _counts[i].bounds.size.height);
        x += width + 6.0;
    }
}
@end

@interface TGGlowSliderCell : UITableViewCell
@property (nonatomic, strong, readonly) UILabel *nameLabel;
@property (nonatomic, strong, readonly) UILabel *valueLabel;
@property (nonatomic, strong, readonly) UISlider *slider;
@end

@implementation TGGlowSliderCell
- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier {
    if ((self = [super initWithStyle:style reuseIdentifier:reuseIdentifier])) {
        self.selectionStyle = UITableViewCellSelectionStyleNone;
        _nameLabel = [UILabel new];
        _valueLabel = [UILabel new];
        _valueLabel.textColor = UIColor.secondaryLabelColor;
        _valueLabel.font = [UIFont monospacedDigitSystemFontOfSize:15 weight:UIFontWeightRegular];
        _slider = [UISlider new];
        _slider.minimumTrackTintColor = UIColor.systemBlueColor;
        for (UIView *view in @[_nameLabel, _valueLabel, _slider]) {
            view.translatesAutoresizingMaskIntoConstraints = NO;
            [self.contentView addSubview:view];
        }
        UILayoutGuide *margins = self.contentView.layoutMarginsGuide;
        [NSLayoutConstraint activateConstraints:@[
            [_nameLabel.topAnchor constraintEqualToAnchor:margins.topAnchor],
            [_nameLabel.leadingAnchor constraintEqualToAnchor:margins.leadingAnchor],
            [_valueLabel.firstBaselineAnchor constraintEqualToAnchor:_nameLabel.firstBaselineAnchor],
            [_valueLabel.trailingAnchor constraintEqualToAnchor:margins.trailingAnchor],
            [_slider.topAnchor constraintEqualToAnchor:_nameLabel.bottomAnchor constant:8],
            [_slider.leadingAnchor constraintEqualToAnchor:margins.leadingAnchor],
            [_slider.trailingAnchor constraintEqualToAnchor:margins.trailingAnchor],
            [_slider.bottomAnchor constraintEqualToAnchor:margins.bottomAnchor],
        ]];
    }
    return self;
}
@end

@interface TGExtra ()
@property (nonatomic, strong) UITableView *tableView;
@property (nonatomic, strong) NSString *cacheSize;
@property (nonatomic, strong) TGGlowPreviewView *glowPreview;
@end

@implementation TGExtra

- (void)viewDidLoad {

	[super viewDidLoad];
	[self setupTableView];
	[self setupIconAsHeader];
	[self setupApplyButton];
	self.title = @"Fuckgram";
	self.overrideUserInterfaceStyle = UIUserInterfaceStyleLight;
	self.view.tintColor = [UIColor systemBlueColor];

	[[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(didChangeLanguage)
                                                 name:@"LanguageChangedNotification"
                                               object:nil];

	[[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(didChangeFakeLocation)
                                                 name:@"TGExtraLocationChanged"
                                               object:nil];

	[[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(didChangeNetworkState)
                                                 name:FGNetworkStateChangedNotification
                                               object:nil];
}

- (void)didChangeNetworkState {
	NSIndexSet *section = [NSIndexSet indexSetWithIndex:[self displaySection:NETWORK]];
	[self.tableView reloadSections:section withRowAnimation:UITableViewRowAnimationNone];
}

- (void)viewWillAppear:(BOOL)animated {
	[super viewWillAppear:animated];
	self.navigationController.navigationBar.tintColor = [UIColor systemBlueColor];
	self.navigationController.view.tintColor = [UIColor systemBlueColor];
}

- (void)didChangeLanguage {
	[self.tableView reloadData];
}

- (void)didChangeFakeLocation {
	NSIndexSet *section = [NSIndexSet indexSetWithIndex:[self displaySection:FAKE_LOCATION]];
	[self.tableView reloadSections:section withRowAnimation:UITableViewRowAnimationAutomatic];
}

- (void)setupTableView {
	self.tableView = [[UITableView alloc] initWithFrame:CGRectZero style:UITableViewStyleInsetGrouped];
	self.tableView.delegate = self;
	self.tableView.dataSource = self;
	self.tableView.translatesAutoresizingMaskIntoConstraints = NO;

	[self.view addSubview:self.tableView];

	[NSLayoutConstraint activateConstraints:@[
    	[self.tableView.topAnchor constraintEqualToAnchor:self.view.topAnchor],
		[self.tableView.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
		[self.tableView.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
		[self.tableView.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor]
	]];
}

- (void)setupIconAsHeader {
    UIView *logoContainer = [[UIView alloc] initWithFrame:CGRectMake(0, 0, self.tableView.frame.size.width, 100)];

    // Logo Image
	//NSString *imagePath = [[NSBundle mainBundle].bundlePath stringByAppendingPathComponent:@"Choco.png"];
	NSData *imageData = [[NSData alloc] initWithBase64EncodedString:TGExtraFuckgramHeaderJPEG options:NSDataBase64DecodingIgnoreUnknownCharacters];
    UIImageView *iconView = [[UIImageView alloc] initWithImage:[UIImage imageWithData:imageData]];
    iconView.translatesAutoresizingMaskIntoConstraints = NO;
    iconView.layer.cornerRadius = 100 / 4;
	iconView.userInteractionEnabled = YES;
    iconView.clipsToBounds = YES;
    iconView.contentMode = UIViewContentModeScaleAspectFill;

    [logoContainer addSubview:iconView];

    [NSLayoutConstraint activateConstraints:@[
        [iconView.centerYAnchor constraintEqualToAnchor:logoContainer.centerYAnchor],
        [iconView.centerXAnchor constraintEqualToAnchor:logoContainer.centerXAnchor],
        [iconView.widthAnchor constraintEqualToConstant:100],
        [iconView.heightAnchor constraintEqualToConstant:100]
    ]];

    self.tableView.tableHeaderView = logoContainer;
}

- (void)setupApplyButton {
	UIButton *applyChangesButton = [UIButton buttonWithType:UIButtonTypeSystem];
	UIImage *applyImage = [UIImage systemImageNamed:@"checkmark.square"];
	applyImage = [applyImage imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
	applyChangesButton.tintColor = [UIColor systemBlueColor];
	[applyChangesButton setImage:applyImage forState:UIControlStateNormal];
	[applyChangesButton addTarget:self action:@selector(applyChanges) forControlEvents:UIControlEventTouchUpInside];
	UIBarButtonItem *applyButtonItem = [[UIBarButtonItem alloc] initWithCustomView:applyChangesButton];
	self.navigationItem.rightBarButtonItems = @[applyButtonItem];
}

- (void)applyChanges {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:TGLoc(@"APPLY")
                                                                   message:TGLoc(@"APPLY_CHANGES")
                                                            preferredStyle:UIAlertControllerStyleAlert];

    UIAlertAction *okAction = [UIAlertAction actionWithTitle:TGLoc(@"OK")
                                                   style:UIAlertActionStyleDefault
                                                 handler:^(UIAlertAction * _Nonnull action) {
		[[UIApplication sharedApplication] performSelector:@selector(suspend)];
		dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
			exit(0);
		});
	}];

    [alert addAction:okAction];

    UIAlertAction *cancelAction = [UIAlertAction actionWithTitle:TGLoc(@"CANCEL")
                                                           style:UIAlertActionStyleCancel
                                                         handler:nil];
    [alert addAction:cancelAction];
    [self presentViewController:alert animated:YES completion:nil];
}

- (UIColor *)dynamicColorBW {
    static dispatch_once_t token;
    static UIColor *cached;
    dispatch_once(&token, ^{
        cached = [UIColor colorWithDynamicProvider:^UIColor * _Nonnull(UITraitCollection * _Nonnull trait) {
            if (trait.userInterfaceStyle == UIUserInterfaceStyleDark) {
                return [UIColor whiteColor];
            } else {
                return [UIColor blackColor];
            }
        }];
    });
    return cached;
}

# pragma mark - UITableViewDataSource

typedef NS_ENUM(NSInteger, TABLE_VIEW_SECTIONS) {
    GHOST_MODE = 0,
    READ_RECEIPT = 1,
    MISC = 2,
    FILE_FIXER = 3,
    FAKE_LOCATION = 4,
    LANGUAGE = 5,
	CREDITS = 6,
    EXTENSIONS = 7,
    REACTION_GLOW = 8,
    NETWORK = 9,
};

typedef NS_ENUM(NSInteger, NETWORK_ROWS) {
    NETWORK_SERVER = 0,
    NETWORK_SYNC = 1,
    NETWORK_AUTO_SYNC = 2,
    NETWORK_CORE = 3,
    NETWORK_UPDATE = 4,
    NETWORK_AUTO_UPDATE = 5,
    NETWORK_DIAGNOSE = 6,
    NETWORK_REVERT = 7,
};

// Fuckgram's own sections are shown first; the TGExtra sections follow in
// their original order. Everything below works with logical section numbers.
- (NSInteger)logicalSection:(NSInteger)section {
	if (section == 0) return REACTION_GLOW;
	if (section == 1) return EXTENSIONS;
	if (section == 2) return NETWORK;
	return section - 3;
}

- (NSInteger)displaySection:(NSInteger)section {
	if (section == REACTION_GLOW) return 0;
	if (section == EXTENSIONS) return 1;
	if (section == NETWORK) return 2;
	return section + 3;
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return 10;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
	switch ([self logicalSection:section]) {
		case GHOST_MODE:
		   return 17;
		case READ_RECEIPT:
		   return 2;
		case MISC:
		   return 2;
		case FILE_FIXER:
		   return 2;
		case FAKE_LOCATION:
		   return 2;
		case LANGUAGE:
		   return 1;
		case CREDITS:
		   return 2;
        case EXTENSIONS:
           return 3;
        case REACTION_GLOW:
           return 4;
        case NETWORK:
           return [FGNetwork shared].canRevertToBundled ? 8 : 7;
		default:
		   return 0;
	}
	return 0;
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {

	switch ([self logicalSection:section]) {
		case GHOST_MODE:
		   return TGLoc(@"GHOST_MODE_SECTION_HEADER");
		case READ_RECEIPT:
		   return TGLoc(@"READ_RECEIPT_SECTION_HEADER");
		case MISC:
		   return TGLoc(@"MISC_SECTION_HEADER");
		case FILE_FIXER:
		   return TGLoc(@"FILE_FIXER_SECTION_HEADER");
		case FAKE_LOCATION:
		   return TGLoc(@"FAKE_LOCATION_SECTION_HEADER");
		case LANGUAGE:
		   return TGLoc(@"LANGUAGE_SECTION_HEADER");
		case CREDITS:
		   return TGLoc(@"CREDITS_SECTION_HEADER");
        case EXTENSIONS:
           return @"Fuckgram";
        case REACTION_GLOW:
           return @"Reaction glow";
        case NETWORK:
           return @"Network";
		default:
		   return nil;
	}
	return nil;
}

- (UITableViewCell *)switchCellFromTableView:(UITableView *)tableView {
	UITableViewCell *switchCell = [tableView dequeueReusableCellWithIdentifier:@"switchCell"];
	if (!switchCell) {
		switchCell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"switchCell"];
	}

	return switchCell;
}

- (UITableViewCell *)normalCellFromTableView:(UITableView *)tableView {
	UITableViewCell *normalCell = [tableView dequeueReusableCellWithIdentifier:@"normalCell"];
	if (!normalCell) {
		normalCell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"normalCell"];
	}

	return normalCell;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
	UITableViewCell *cell;
	NSIndexPath *displayPath = indexPath;
	indexPath = [NSIndexPath indexPathForRow:indexPath.row inSection:[self logicalSection:indexPath.section]];

	if (indexPath.section == REACTION_GLOW && indexPath.row > 0) {
		return [self glowCellForRow:indexPath.row tableView:tableView];
	}
	if (indexPath.section == NETWORK && indexPath.row != NETWORK_AUTO_SYNC &&
	    indexPath.row != NETWORK_AUTO_UPDATE) {
		return [self networkCellForRow:indexPath.row tableView:tableView];
	}

	if (indexPath.section == 0) { // GHOST MOODE
		cell = [self switchCellFromTableView:tableView];
		cell.imageView.image = nil;

		if (indexPath.row == 0) {
			cell.textLabel.text = TGLoc(@"DISABLE_ONLINE_STATUS_TITLE");
			cell.detailTextLabel.text = TGLoc(@"DISABLE_ONLINE_STATUS_SUBTITLE");
		}
		else if (indexPath.row == 1) {
			cell.textLabel.text = TGLoc(@"DISABLE_TYPING_STATUS_TITLE");
			cell.detailTextLabel.text = TGLoc(@"DISABLE_TYPING_STATUS_SUBTITLE");
		}
		else if (indexPath.row == 2) {
			cell.textLabel.text = TGLoc(@"DISABLE_RECORDING_VIDEO_STATUS_TITLE");
			cell.detailTextLabel.text = TGLoc(@"DISABLE_RECORDING_VIDEO_STATUS_SUBTITLE");
		}
		else if (indexPath.row == 3) {
			cell.textLabel.text = TGLoc(@"DISABLE_UPLOADING_VIDEO_STATUS_TITLE");
			cell.detailTextLabel.text = TGLoc(@"DISABLE_UPLOADING_VIDEO_STATUS_SUBTITLE");
		}
		else if (indexPath.row == 4) {
			cell.textLabel.text = TGLoc(@"DISABLE_VC_MESSAGE_RECORDING_STATUS_TITLE");
			cell.detailTextLabel.text = TGLoc(@"DISABLE_VC_MESSAGE_RECORDING_STATUS_SUBTITLE");
		}
		else if (indexPath.row == 5) {
			cell.textLabel.text = TGLoc(@"DISABLE_VC_MESSAGE_UPLOADING_STATUS_TITLE");
			cell.detailTextLabel.text = TGLoc(@"DISABLE_VC_MESSAGE_UPLOADING_STATUS_SUBTITLE");
		}
		else if (indexPath.row == 6) {
			cell.textLabel.text = TGLoc(@"DISABLE_UPLOADING_PHOTO_STATUS_TITLE");
			cell.detailTextLabel.text = TGLoc(@"DISABLE_UPLOADING_PHOTO_STATUS_SUBTITLE");
		}
		else if (indexPath.row == 7) {
			cell.textLabel.text = TGLoc(@"DISABLE_UPLOADING_FILE_STATUS_TITLE");
			cell.detailTextLabel.text = TGLoc(@"DISABLE_UPLOADING_FILE_STATUS_SUBTITLE");
		}
		else if (indexPath.row == 8) {
			cell.textLabel.text = TGLoc(@"DISABLE_CHOOSING_LOCATION_STATUS_TITLE");
			cell.detailTextLabel.text = TGLoc(@"DISABLE_CHOOSING_LOCATION_STATUS_SUBTITLE");
		}
		else if (indexPath.row == 9) {
			cell.textLabel.text = TGLoc(@"DISABLE_CHOOSING_CONTACT_TITLE");
			cell.detailTextLabel.text = TGLoc(@"DISABLE_CHOOSING_CONTACT_SUBTITLE");
		}
		else if (indexPath.row == 10) {
			cell.textLabel.text = TGLoc(@"DISABLE_PLAYING_GAME_STATUS_TITLE");
			cell.detailTextLabel.text = TGLoc(@"DISABLE_PLAYING_GAME_STATUS_SUBTITLE");
		}
		else if (indexPath.row == 11) {
			cell.textLabel.text = TGLoc(@"DISABLE_RECORDING_ROUND_VIDEO_STATUS_TITLE");
			cell.detailTextLabel.text = TGLoc(@"DISABLE_RECORDING_ROUND_VIDEO_STATUS_SUBTITLE");
		}
		else if (indexPath.row == 12) {
			cell.textLabel.text = TGLoc(@"DISABLE_UPLOADING_ROUND_VIDEO_STATUS_TITLE");
			cell.detailTextLabel.text = TGLoc(@"DISABLE_UPLOADING_ROUND_VIDEO_STATUS_SUBTITLE");
		}
		else if (indexPath.row == 13) {
			cell.textLabel.text = TGLoc(@"DISABLE_SPEAKING_IN_GROUP_CALL_STATUS_TITLE");
			cell.detailTextLabel.text = TGLoc(@"DISABLE_SPEAKING_IN_GROUP_CALL_STATUS_SUBTITLE");
		}
		else if (indexPath.row == 14) {
			cell.textLabel.text = TGLoc(@"DISABLE_CHOOSING_STICKER_STATUS_TITLE");
			cell.detailTextLabel.text = TGLoc(@"DISABLE_CHOOSING_STICKER_STATUS_SUBTITLE");
		}
		else if (indexPath.row == 15) {
			cell.textLabel.text = TGLoc(@"DISABLE_EMOJI_INTERACTION_STATUS_TITLE");
			cell.detailTextLabel.text = TGLoc(@"DISABLE_EMOJI_INTERACTION_STATUS_SUBTITLE");
		}
		else if (indexPath.row == 16) {
			cell.textLabel.text = TGLoc(@"DISABLE_EMOJI_ACKNOWLEDGEMENT_STATUS_TITLE");
			cell.detailTextLabel.text = TGLoc(@"DISABLE_EMOJI_ACKNOWLEDGEMENT_STATUS_SUBTITLE");
		}

		UISwitch *toggle = (UISwitch *)cell.accessoryView;
		if (!toggle || ![toggle isKindOfClass:[UISwitch class]]) {
			toggle = [[UISwitch alloc] init];
		}

		NSString *switchKey = [self switchKeyForIndexPath:indexPath];
		toggle.on = [[NSUserDefaults standardUserDefaults] boolForKey:switchKey];
		[toggle removeTarget:self action:@selector(switchChanged:) forControlEvents:UIControlEventValueChanged];
		[toggle addTarget:self action:@selector(switchChanged:) forControlEvents:UIControlEventValueChanged];
		toggle.tag = 1000 + (indexPath.section *1000) + indexPath.row;
		cell.accessoryView = toggle;

		cell.textLabel.numberOfLines = 0;
		cell.detailTextLabel.numberOfLines = 0;
		return cell;

	}
	else if (indexPath.section == 1) { // Read Receipts
		cell = [self switchCellFromTableView:tableView];
		cell.imageView.image = nil;

		if (indexPath.row == 0) {
			cell.textLabel.text = TGLoc(@"DISABLE_MESSAGE_READ_RECEIPT_TITLE");
			cell.detailTextLabel.text = TGLoc(@"DISABLE_MESSAGE_READ_RECEIPT_SUBTITLE");
		}
		else if (indexPath.row == 1) {
			cell.textLabel.text = TGLoc(@"DISABLE_STORY_READ_RECEIPT_TITLE");
			cell.detailTextLabel.text = TGLoc(@"DISABLE_STORY_READ_RECEIPT_SUBTITLE");
		}

		UISwitch *toggle = (UISwitch *)cell.accessoryView;
		if (!toggle || ![toggle isKindOfClass:[UISwitch class]]) {
			toggle = [[UISwitch alloc] init];
		}

		NSString *switchKey = [self switchKeyForIndexPath:indexPath];
		toggle.on = [[NSUserDefaults standardUserDefaults] boolForKey:switchKey];
		[toggle removeTarget:self action:@selector(switchChanged:) forControlEvents:UIControlEventValueChanged];
		[toggle addTarget:self action:@selector(switchChanged:) forControlEvents:UIControlEventValueChanged];
		toggle.tag = 1000 + (indexPath.section *1000) + indexPath.row;
		cell.accessoryView = toggle;

		cell.textLabel.numberOfLines = 0;
		cell.detailTextLabel.numberOfLines = 0;
		return cell;
	}
	else if (indexPath.section == 2) { // MISC
		cell = [self switchCellFromTableView:tableView];
		cell.imageView.image = nil;

		if (indexPath.row == 0) {
			cell.textLabel.text = TGLoc(@"DISABLE_ALL_ADS_TITLE");
			cell.detailTextLabel.text = TGLoc(@"DISABLE_ALL_ADS_SUBTITLE");
		}
		else if (indexPath.row == 1) {
			cell.textLabel.text = TGLoc(@"ENABLE_SAVING_PROTECTED_CONTENT_TITLE");
			cell.detailTextLabel.text = TGLoc(@"ENABLE_SAVING_PROTECTED_CONTENT_SUBTITLE");
		}

		UISwitch *toggle = (UISwitch *)cell.accessoryView;
		if (!toggle || ![toggle isKindOfClass:[UISwitch class]]) {
			toggle = [[UISwitch alloc] init];
		}

		NSString *switchKey = [self switchKeyForIndexPath:indexPath];
		toggle.on = [[NSUserDefaults standardUserDefaults] boolForKey:switchKey];
		[toggle removeTarget:self action:@selector(switchChanged:) forControlEvents:UIControlEventValueChanged];
		[toggle addTarget:self action:@selector(switchChanged:) forControlEvents:UIControlEventValueChanged];
		toggle.tag = 1000 + (indexPath.section *1000) + indexPath.row;
		cell.accessoryView = toggle;

		cell.textLabel.numberOfLines = 0;
		cell.detailTextLabel.numberOfLines = 0;
		return cell;

	}
	if (indexPath.section == 3) { // File Picker Fix
		if (indexPath.row ==0) { //Enable File Picker Fix
			cell = [self switchCellFromTableView:tableView];

			cell.imageView.image = [UIImage systemImageNamed:@"folder.fill.badge.gear"];
			cell.imageView.tintColor = [self dynamicColorBW];
			cell.textLabel.text = TGLoc(@"FIX_FILE_PICKER_TITLE");
			cell.detailTextLabel.text = TGLoc(@"FIX_FILE_PICKER_SUBTITLE");

			UISwitch *toggle = (UISwitch *)cell.accessoryView;
			if (!toggle || ![toggle isKindOfClass:[UISwitch class]]) {
				toggle = [[UISwitch alloc] init];
			}

			NSString *switchKey = [self switchKeyForIndexPath:indexPath];
			toggle.on = [[NSUserDefaults standardUserDefaults] boolForKey:switchKey];
			[toggle removeTarget:self action:@selector(switchChanged:) forControlEvents:UIControlEventValueChanged];
		[toggle addTarget:self action:@selector(switchChanged:) forControlEvents:UIControlEventValueChanged];
			toggle.tag = 1000 + (indexPath.section *1000) + indexPath.row;
			cell.accessoryView = toggle;

			cell.textLabel.numberOfLines = 0;
			cell.detailTextLabel.numberOfLines = 0;
			return cell;
		}

		if (indexPath.row == 1) {
			cell = [self normalCellFromTableView:tableView];
			cell.imageView.image = nil;

		    cell.textLabel.text = TGLoc(@"CLEAR_FILE_PICKER_CACHE_TITLE");
		    cell.detailTextLabel.text = TGLoc(@"CLEAR_FILE_PICKER_CACHE_SUBTITLE");
		    cell.imageView.image = [UIImage systemImageNamed:@"trash"];
		    cell.imageView.tintColor = [UIColor redColor];

		    // Initially show a UIActivityIndicator
		    UIActivityIndicatorView *loadingIcon = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
		    [loadingIcon startAnimating];
		    cell.accessoryView = loadingIcon;

		    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_HIGH, 0), ^{
				if (!self.cacheSize) {
					self.cacheSize = [self sizeOfUglyFileFixDirectory];
				}

		        dispatch_async(dispatch_get_main_queue(), ^{
					UITableViewCell *currentCell = [tableView cellForRowAtIndexPath:displayPath];
					if (currentCell == cell) {
						UILabel *sizeLabel = [[UILabel alloc] init];
						sizeLabel.text = self.cacheSize;
						cell.accessoryView = sizeLabel;

						[sizeLabel sizeToFit];
					}
		        });
		    });

			cell.textLabel.numberOfLines = 0;
			cell.detailTextLabel.numberOfLines = 0;
			return cell;
		}
	}

	if (indexPath.section == 4) { // Fake Location
		if (indexPath.row ==0) {
			cell = [self switchCellFromTableView:tableView];

			cell.imageView.image = [UIImage systemImageNamed:@"location.fill"];
			cell.imageView.tintColor = [self dynamicColorBW];
			cell.textLabel.text = TGLoc(@"ENABLE_FAKE_LOCATION_TITLE");
			cell.detailTextLabel.text = TGLoc(@"ENABLE_FAKE_LOCATION_SUBTITLE");

			UISwitch *toggle = (UISwitch *)cell.accessoryView;
			if (!toggle || ![toggle isKindOfClass:[UISwitch class]]) {
				toggle = [[UISwitch alloc] init];
			}

			NSString *switchKey = [self switchKeyForIndexPath:indexPath];
			toggle.on = [[NSUserDefaults standardUserDefaults] boolForKey:switchKey];
			[toggle removeTarget:self action:@selector(switchChanged:) forControlEvents:UIControlEventValueChanged];
		[toggle addTarget:self action:@selector(switchChanged:) forControlEvents:UIControlEventValueChanged];
			toggle.tag = 1000 + (indexPath.section *1000) + indexPath.row;
			cell.accessoryView = toggle;
		}

		if (indexPath.row == 1) {
			cell = [self normalCellFromTableView:tableView];

			cell.imageView.image = [UIImage systemImageNamed:@"location.fill"];
			cell.imageView.tintColor = [self dynamicColorBW];
			cell.textLabel.text = TGLoc(@"SELECT_FAKE_LOCATION_TITLE");

			NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
			CGFloat savedLongitude = [defaults floatForKey:FAKE_LONGITUDE_KEY];
			CGFloat savedLatitude = [defaults floatForKey:FAKE_LATITUDE_KEY];

			NSString *savedCord = [NSString stringWithFormat:@"lon :%f\nlat :%f", savedLongitude, savedLatitude];

			cell.textLabel.numberOfLines = 0;
			cell.detailTextLabel.text = savedCord;
		}
		cell.detailTextLabel.numberOfLines = 0;
		return cell;
	}

	if (indexPath.section == 5) { // Language
		cell = [self normalCellFromTableView:tableView];
		if (indexPath.row == 0) {
			cell.textLabel.text = @"Change Language";
			cell.detailTextLabel.text = @"";
			cell.imageView.image = [UIImage systemImageNamed:@"globe"];
			cell.imageView.tintColor = [self dynamicColorBW];
			cell.imageView.layer.cornerRadius = 40/8;
			cell.imageView.layer.masksToBounds = YES;
			cell.accessoryView = nil;

			cell.textLabel.numberOfLines = 0;
			cell.detailTextLabel.numberOfLines = 0;
			return cell;
		}
	}

	if (indexPath.section == 6) { // Credits
		cell = [self normalCellFromTableView:tableView];

		if (indexPath.row == 0) {
			cell.textLabel.text = @"Chocolate Fluffy (Dumb Whore)";
			cell.detailTextLabel.text = @"Developer";
			cell.detailTextLabel.textColor = [UIColor secondaryLabelColor];
			NSData *imageData = [[NSData alloc] initWithBase64EncodedString:CHOCOPNG options:NSDataBase64DecodingIgnoreUnknownCharacters];
			cell.imageView.image = [UIImage imageWithData:imageData scale:2.0];
			cell.imageView.layer.cornerRadius = 40/8;
			cell.imageView.layer.masksToBounds = YES;
			cell.accessoryView = nil;

		}
		else if (indexPath.row == 1) {
			cell.textLabel.text = TGLoc(@"DISCLAIMER");
			cell.detailTextLabel.text = @"A note from whore";
			cell.imageView.image = [UIImage systemImageNamed:@"note.text"];
			cell.imageView.tintColor = [self dynamicColorBW];
			cell.accessoryView = nil;
			cell.detailTextLabel.textColor = [UIColor secondaryLabelColor];
		}
		cell.textLabel.numberOfLines = 0;
		cell.detailTextLabel.numberOfLines = 0;
		return cell;
	}


    if (indexPath.section == EXTENSIONS || indexPath.section == REACTION_GLOW ||
        indexPath.section == NETWORK) {
        cell = [self switchCellFromTableView:tableView];
        cell.imageView.image = nil;
        NSArray *titles = @[@"Allow explicit content", @"Use iPhone mic", @"Never stop music"];
        NSArray *details = @[@"Removes the explicit content gate when enabled.",
            @"Records voice and video messages with the iPhone microphone, ignoring AirPods and other headsets.",
            @"Keeps music playing on the Bluetooth device while recording a message, using the iPhone microphone."];
        if (indexPath.section == REACTION_GLOW) {
            cell.textLabel.text = @"Reaction glow";
            cell.detailTextLabel.text = @"Replaces the reaction pill with a color halo around the icon.";
        } else if (indexPath.section == NETWORK) {
            BOOL sync = indexPath.row == NETWORK_AUTO_SYNC;
            cell.textLabel.text = sync ? @"Sync automatically" : @"Install updates automatically";
            cell.detailTextLabel.text = sync
                ? @"Downloads settings on launch and uploads them a few seconds after a change."
                : @"Downloads and installs new tweak versions in the background. They apply on the next launch.";
        } else {
            cell.textLabel.text = titles[indexPath.row];
            cell.detailTextLabel.text = details[indexPath.row];
        }
        UISwitch *toggle = (UISwitch *)cell.accessoryView;
        if (![toggle isKindOfClass:[UISwitch class]]) toggle = [[UISwitch alloc] init];
        NSString *key = [self switchKeyForIndexPath:indexPath];
        toggle.on = [[NSUserDefaults standardUserDefaults] boolForKey:key];
        [toggle removeTarget:self action:@selector(switchChanged:) forControlEvents:UIControlEventValueChanged];
        [toggle addTarget:self action:@selector(switchChanged:) forControlEvents:UIControlEventValueChanged];
        toggle.tag = 1000 + (indexPath.section * 1000) + indexPath.row;
        cell.accessoryView = toggle;
        cell.textLabel.numberOfLines = 0;
        cell.detailTextLabel.numberOfLines = 0;
        return cell;
    }

    return cell;
}

- (UITableViewCell *)glowCellForRow:(NSInteger)row tableView:(UITableView *)tableView {
	if (row == 1) {
		UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"glowPreviewCell"];
		if (!cell) {
			cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"glowPreviewCell"];
			cell.selectionStyle = UITableViewCellSelectionStyleNone;
		}
		if (!self.glowPreview) {
			self.glowPreview = [TGGlowPreviewView new];
			[self updateGlowPreview];
		}
		if (self.glowPreview.superview != cell.contentView) {
			[self.glowPreview removeFromSuperview];
			self.glowPreview.translatesAutoresizingMaskIntoConstraints = NO;
			[cell.contentView addSubview:self.glowPreview];
			UILayoutGuide *margins = cell.contentView.layoutMarginsGuide;
			[NSLayoutConstraint activateConstraints:@[
				[self.glowPreview.topAnchor constraintEqualToAnchor:margins.topAnchor],
				[self.glowPreview.bottomAnchor constraintEqualToAnchor:margins.bottomAnchor],
				[self.glowPreview.leadingAnchor constraintEqualToAnchor:margins.leadingAnchor],
				[self.glowPreview.trailingAnchor constraintEqualToAnchor:margins.trailingAnchor],
				[self.glowPreview.heightAnchor constraintEqualToConstant:120],
			]];
		}
		return cell;
	}

	TGGlowSliderCell *cell = [tableView dequeueReusableCellWithIdentifier:@"glowSliderCell"];
	if (!cell) cell = [[TGGlowSliderCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"glowSliderCell"];
	BOOL isSize = row == 2;
	cell.nameLabel.text = isSize ? @"Glow size" : @"Glow brightness";
	cell.slider.minimumValue = isSize ? TGExtraReactionGlowSizeMin : TGExtraReactionGlowBrightnessMin;
	cell.slider.maximumValue = isSize ? TGExtraReactionGlowSizeMax : TGExtraReactionGlowBrightnessMax;
	cell.slider.value = isSize ? TGExtraReactionGlowSize() : TGExtraReactionGlowBrightness();
	cell.slider.tag = row;
	cell.valueLabel.text = [NSString stringWithFormat:@"%.1f\u00D7", cell.slider.value];
	[cell.slider removeTarget:nil action:NULL forControlEvents:UIControlEventAllEvents];
	[cell.slider addTarget:self action:@selector(glowSliderChanged:) forControlEvents:UIControlEventValueChanged];
	[cell.slider addTarget:self action:@selector(glowSliderFinished:)
		forControlEvents:UIControlEventTouchUpInside | UIControlEventTouchUpOutside | UIControlEventTouchCancel];
	return cell;
}

- (void)updateGlowPreview {
	[self.glowPreview updateWithSize:TGExtraReactionGlowSize()
	                      brightness:TGExtraReactionGlowBrightness()
	                         enabled:TGExtraReactionGlowEnabled()];
}

- (void)glowSliderChanged:(UISlider *)slider {
	NSString *key = slider.tag == 2 ? TGExtraReactionGlowSizeKey : TGExtraReactionGlowBrightnessKey;
	[[NSUserDefaults standardUserDefaults] setDouble:slider.value forKey:key];
	TGGlowSliderCell *cell = (TGGlowSliderCell *)slider.superview.superview;
	if ([cell isKindOfClass:TGGlowSliderCell.class]) {
		cell.valueLabel.text = [NSString stringWithFormat:@"%.1f\u00D7", slider.value];
	}
	[self updateGlowPreview];
}

// Visible reactions are resampled only when the finger lifts, not per tick.
- (void)glowSliderFinished:(UISlider *)slider {
	[[NSNotificationCenter defaultCenter] postNotificationName:TGExtraFeaturesChangedNotification
	                                                    object:TGExtraReactionGlowKey];
}

- (void)tableView:(UITableView *)tableView willDisplayCell:(UITableViewCell *)cell forRowAtIndexPath:(NSIndexPath *)indexPath {
	if ([cell.accessoryView isKindOfClass:UISwitch.class]) {
		((UISwitch *)cell.accessoryView).onTintColor = [UIColor systemBlueColor];
	}
}

# pragma mark - Network

- (UITableViewCell *)networkCellForRow:(NSInteger)row tableView:(UITableView *)tableView {
	UITableViewCell *cell = [self normalCellFromTableView:tableView];
	FGNetwork *network = [FGNetwork shared];
	cell.accessoryView = nil;
	cell.accessoryType = UITableViewCellAccessoryNone;
	cell.textLabel.textColor = [UIColor labelColor];
	cell.detailTextLabel.textColor = [UIColor secondaryLabelColor];
	cell.imageView.tintColor = [UIColor systemBlueColor];
	cell.textLabel.numberOfLines = 0;
	cell.detailTextLabel.numberOfLines = 0;
	switch (row) {
		case NETWORK_SERVER: {
			NSString *host = [NSURL URLWithString:network.serverURL].host ?: network.serverURL;
			cell.imageView.image = [UIImage systemImageNamed:@"server.rack"];
			cell.textLabel.text = @"Server";
			cell.detailTextLabel.text = network.isConfigured ? host : [host stringByAppendingString:@" · no sync key"];
			cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
			break;
		}
		case NETWORK_SYNC:
			cell.imageView.image = [UIImage systemImageNamed:@"arrow.triangle.2.circlepath"];
			cell.textLabel.text = @"Sync settings";
			cell.detailTextLabel.text = network.syncStatus;
			if (network.syncState == FGSyncStateConflict || network.syncState == FGSyncStateFailed) {
				cell.detailTextLabel.textColor = [UIColor systemRedColor];
			}
			if (network.syncState == FGSyncStateBusy) {
				UIActivityIndicatorView *spinner = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
				[spinner startAnimating];
				cell.accessoryView = spinner;
			}
			break;
		case NETWORK_CORE: {
			cell.imageView.image = [UIImage systemImageNamed:@"shippingbox"];
			cell.textLabel.text = @"Tweak core";
			NSString *error = network.loaderError;
			cell.detailTextLabel.text = error ? [NSString stringWithFormat:@"%@\n%@", network.coreDescription, error]
			                                  : network.coreDescription;
			if (error) cell.detailTextLabel.textColor = [UIColor systemOrangeColor];
			break;
		}
		case NETWORK_UPDATE:
			cell.imageView.image = [UIImage systemImageNamed:@"arrow.down.circle"];
			cell.textLabel.text = network.updateState == FGUpdateStateInstalled ? @"Restart to update" : @"Check for updates";
			cell.detailTextLabel.text = network.updateStatus;
			if (network.updateState == FGUpdateStateFailed) cell.detailTextLabel.textColor = [UIColor systemRedColor];
			if (network.updateState == FGUpdateStateAvailable || network.updateState == FGUpdateStateInstalled) {
				cell.textLabel.textColor = [UIColor systemBlueColor];
			}
			if (network.updateState == FGUpdateStateChecking || network.updateState == FGUpdateStateDownloading) {
				UIActivityIndicatorView *spinner = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
				[spinner startAnimating];
				cell.accessoryView = spinner;
			}
			break;
		case NETWORK_DIAGNOSE:
			cell.imageView.image = [UIImage systemImageNamed:@"stethoscope"];
			cell.textLabel.text = @"Diagnose update loading";
			cell.detailTextLabel.text = @"Checks whether iOS accepts downloaded code and sends the report to the server.";
			break;
		case NETWORK_REVERT:
			cell.imageView.image = [UIImage systemImageNamed:@"arrow.uturn.backward"];
			cell.imageView.tintColor = [UIColor systemRedColor];
			cell.textLabel.text = @"Use bundled core";
			cell.textLabel.textColor = [UIColor systemRedColor];
			cell.detailTextLabel.text = @"Drops the downloaded core and goes back to the one inside the IPA.";
			break;
	}
	return cell;
}

- (void)didSelectNetworkRow:(NSInteger)row {
	FGNetwork *network = [FGNetwork shared];
	switch (row) {
		case NETWORK_SERVER:
			[self showServerSettings];
			break;
		case NETWORK_SYNC:
			if (network.syncState == FGSyncStateConflict) [self showSyncConflict];
			else if (!network.isConfigured) [self showServerSettings];
			else [network syncNow];
			break;
		case NETWORK_UPDATE:
			if (!network.isConfigured) [self showServerSettings];
			else if (network.updateState == FGUpdateStateAvailable) [network installUpdate];
			else if (network.updateState == FGUpdateStateInstalled) [self applyChanges];
			else [network checkForUpdate];
			break;
		case NETWORK_DIAGNOSE: {
			UIAlertController *progress = [UIAlertController alertControllerWithTitle:@"Diagnosing…"
				message:nil preferredStyle:UIAlertControllerStyleAlert];
			[self presentViewController:progress animated:YES completion:nil];
			[network diagnoseUpdateLoading:^(NSString *summary) {
				dispatch_async(dispatch_get_main_queue(), ^{
					[progress dismissViewControllerAnimated:YES completion:^{
						UIAlertController *result = [UIAlertController alertControllerWithTitle:@"Diagnostics"
							message:summary preferredStyle:UIAlertControllerStyleAlert];
						[result addAction:[UIAlertAction actionWithTitle:TGLoc(@"OK") style:UIAlertActionStyleDefault handler:nil]];
						[self presentViewController:result animated:YES completion:nil];
					}];
				});
			}];
			break;
		}
		case NETWORK_REVERT: {
			UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"Use bundled core?"
				message:@"The downloaded update is removed. Telegram restarts with the core that came with the IPA."
				preferredStyle:UIAlertControllerStyleAlert];
			[alert addAction:[UIAlertAction actionWithTitle:TGLoc(@"CANCEL") style:UIAlertActionStyleCancel handler:nil]];
			[alert addAction:[UIAlertAction actionWithTitle:@"Use bundled" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *action) {
				[network revertToBundledCore];
				[self.tableView reloadData];
			}]];
			[self presentViewController:alert animated:YES completion:nil];
			break;
		}
	}
}

- (void)showServerSettings {
	FGNetwork *network = [FGNetwork shared];
	UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"Server"
		message:@"Server address and the sync key printed by `fuckgram_server.py init`."
		preferredStyle:UIAlertControllerStyleAlert];
	[alert addTextFieldWithConfigurationHandler:^(UITextField *field) {
		field.placeholder = @"https://fuckmmw.space/fuckgram";
		field.text = network.serverURL;
		field.keyboardType = UIKeyboardTypeURL;
		field.autocapitalizationType = UITextAutocapitalizationTypeNone;
		field.autocorrectionType = UITextAutocorrectionTypeNo;
	}];
	[alert addTextFieldWithConfigurationHandler:^(UITextField *field) {
		field.placeholder = @"Sync key (fg_…)";
		field.text = network.syncKey;
		field.secureTextEntry = YES;
		field.autocapitalizationType = UITextAutocapitalizationTypeNone;
		field.autocorrectionType = UITextAutocorrectionTypeNo;
	}];
	[alert addAction:[UIAlertAction actionWithTitle:TGLoc(@"CANCEL") style:UIAlertActionStyleCancel handler:nil]];
	[alert addAction:[UIAlertAction actionWithTitle:@"Save" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
		network.serverURL = alert.textFields[0].text;
		network.syncKey = alert.textFields[1].text;
		[self.tableView reloadData];
		if (!network.isConfigured) return;
		[network testConnection:^(NSString *error) {
			NSString *title = error ? @"Connection failed" : @"Connected";
			UIAlertController *result = [UIAlertController alertControllerWithTitle:title
				message:error ?: @"The server accepted the sync key." preferredStyle:UIAlertControllerStyleAlert];
			[result addAction:[UIAlertAction actionWithTitle:TGLoc(@"OK") style:UIAlertActionStyleDefault handler:^(UIAlertAction *ok) {
				if (error) return;
				[network syncNow];
				[network checkForUpdate];
			}]];
			[self presentViewController:result animated:YES completion:nil];
		}];
	}]];
	[self presentViewController:alert animated:YES completion:nil];
}

- (void)showSyncConflict {
	FGNetwork *network = [FGNetwork shared];
	UIAlertController *sheet = [UIAlertController alertControllerWithTitle:@"Settings differ"
		message:@"Settings were changed on this device and on the server since the last sync. Which copy should win?"
		preferredStyle:UIAlertControllerStyleActionSheet];
	[sheet addAction:[UIAlertAction actionWithTitle:@"Upload this device's settings" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
		[network resolveConflictByUploading:YES];
	}]];
	[sheet addAction:[UIAlertAction actionWithTitle:@"Download server settings" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
		[network resolveConflictByUploading:NO];
		[self.tableView reloadData];
	}]];
	[sheet addAction:[UIAlertAction actionWithTitle:TGLoc(@"CANCEL") style:UIAlertActionStyleCancel handler:nil]];
	sheet.popoverPresentationController.sourceView = self.view;
	[self presentViewController:sheet animated:YES completion:nil];
}

# pragma mark - UITableViewDelegate

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
	indexPath = [NSIndexPath indexPathForRow:indexPath.row inSection:[self logicalSection:indexPath.section]];

	if (indexPath.section == FILE_FIXER) { // File Picker Fix
		if (indexPath.row == 1) {
			[self clearFilePickerFixCache];
		}
	}

	if (indexPath.section == FAKE_LOCATION) { // Fake Location
		if (indexPath.row == 1) {
			[self showLocationSelector];
		}
	}

	if (indexPath.section == NETWORK) {
		[self didSelectNetworkRow:indexPath.row];
	}

	if (indexPath.section == LANGUAGE) { // Language
		if (indexPath.row == 0) {
			[self showLanguageSelector];
		}
	}

    if (indexPath.section == CREDITS) {
		if (indexPath.row == 0) {
			NSString *base64String = @"aHR0cHM6Ly90Lm1lL3VsdGltYXRlUG9pc29u";
	        NSData *decodedData = [[NSData alloc] initWithBase64EncodedString:base64String options:0];
	        NSString *decodedURL = [[NSString alloc] initWithData:decodedData encoding:NSUTF8StringEncoding];

	        NSURL *url = [NSURL URLWithString:decodedURL];
	        if ([[UIApplication sharedApplication] canOpenURL:url]) {
	            [[UIApplication sharedApplication] openURL:url options:@{} completionHandler:nil];
	        }
		}
		else if (indexPath.row == 1) {
		    [self showDisclaimer];
		}
    }
}

- (void)switchChanged:(UISwitch *)sender {
    NSInteger adjustedTag = sender.tag - 1000;
    NSInteger section = adjustedTag / 1000;
    NSInteger row = adjustedTag % 1000;

    NSIndexPath *indexPath = [NSIndexPath indexPathForRow:row inSection:section];
    NSString *switchKey = [self switchKeyForIndexPath:indexPath];

    if (switchKey) {
        [[NSUserDefaults standardUserDefaults] setBool:sender.isOn forKey:switchKey];
        [[NSNotificationCenter defaultCenter] postNotificationName:TGExtraFeaturesChangedNotification
                                                            object:switchKey];
    }
    if (section == REACTION_GLOW) [self updateGlowPreview];
    if (section == NETWORK && sender.isOn) {
        if (row == NETWORK_AUTO_SYNC) [[FGNetwork shared] syncNow];
        else [[FGNetwork shared] checkForUpdate];
    }
}

- (NSString *)switchKeyForIndexPath:(NSIndexPath *)indexPath {
    switch (indexPath.section) {
        case 0:
            switch (indexPath.row) {
                case 0: return kDisableOnlineStatus;
                case 1: return kDisableTypingStatus;
                case 2: return kDisableRecordingVideoStatus;
                case 3: return kDisableUploadingVideoStatus;
                case 4: return kDisableRecordingVoiceStatus;
                case 5: return kDisableUploadingVoiceStatus;
                case 6: return kDisableUploadingPhotoStatus;
                case 7: return kDisableUploadingFileStatus;
                case 8: return kDisableChoosingLocationStatus;
                case 9: return kDisableChoosingContactStatus;
                case 10: return kDisablePlayingGameStatus;
                case 11: return kDisableRecordingRoundVideoStatus;
                case 12: return kDisableUploadingRoundVideoStatus;
                case 13: return kDisableSpeakingInGroupCallStatus;
                case 14: return kDisableChoosingStickerStatus;
                case 15: return kDisableEmojiInteractionStatus;
                case 16: return kDisableEmojiAcknowledgementStatus;
                default: return nil;
            }
        case 1:
            switch (indexPath.row) {
                case 0: return kDisableMessageReadReceipt;
                case 1: return kDisableStoriesReadReceipt;
                default: return nil;
            }
        case 2:
            switch (indexPath.row) {
                case 0: return kDisableAllAds;
                case 1: return kDisableForwardRestriction;
                default: return nil;
            }
        case 3:
            switch (indexPath.row) {
                case 0: return FILE_PICKER_FIX_KEY;
                default: return nil;
            }
        case 4:
            switch (indexPath.row) {
                case 0: return FAKE_LOCATION_ENABLED_KEY;
                default: return nil;
            }
        case EXTENSIONS:
            switch (indexPath.row) {
                case 0: return @"TGExtraAllowExplicitContent";
                case 1: return TGExtraUseIPhoneMicKey;
                case 2: return TGExtraNeverStopMusicKey;
                default: return nil;
            }
        case REACTION_GLOW:
            return indexPath.row == 0 ? TGExtraReactionGlowKey : nil;
        case NETWORK:
            if (indexPath.row == NETWORK_AUTO_SYNC) return FGNetworkAutoSyncKey;
            if (indexPath.row == NETWORK_AUTO_UPDATE) return FGNetworkAutoUpdateKey;
            return nil;
        default:
            return nil;
    }
}

- (NSString *)sizeOfUglyFileFixDirectory {
	NSString *uglyFixDirectory = [NSTemporaryDirectory() stringByAppendingPathComponent:FILE_PICKER_PATH];

    // Calculate size of it recursively
    unsigned long long totalSize = 0;
    NSFileManager *fileManager = [NSFileManager defaultManager];
    NSArray *contents = [fileManager subpathsAtPath:uglyFixDirectory];

    for (NSString *path in contents) {
        NSString *fullPath = [uglyFixDirectory stringByAppendingPathComponent:path];
        BOOL isDirectory;
        if ([fileManager fileExistsAtPath:fullPath isDirectory:&isDirectory]) {
            if (!isDirectory) {
                NSDictionary *attributes = [fileManager attributesOfItemAtPath:fullPath error:nil];
                totalSize += [attributes fileSize];
            }
        }
    }

    // Format the size into MB or GB
    NSString *formattedSize;
    if (totalSize >= 1024 * 1024 * 1024) { // if the size is >= 1GB
        formattedSize = [NSString stringWithFormat:@"%.2f GB", totalSize / (1024.0 * 1024.0 * 1024.0)];
    } else {
        formattedSize = [NSString stringWithFormat:@"%.2f MB", totalSize / (1024.0 * 1024.0)];
    }
	return formattedSize;
}

- (void)showDisclaimer {
	UIAlertController *alert = [UIAlertController alertControllerWithTitle:TGLoc(@"DISCLAIMER")
		              message:TGLoc(@"AUTHOR_MESSAGE")
		       preferredStyle:UIAlertControllerStyleAlert];

    UIAlertAction *okAction = [UIAlertAction actionWithTitle:TGLoc(@"OK")
                                                       style:UIAlertActionStyleDefault
                                                     handler:nil];

    [alert addAction:okAction];

    [self presentViewController:alert animated:YES completion:nil];
}

- (void)showLanguageSelector {
	LanguageSelector *ui = [LanguageSelector new];
	UINavigationController *navVC = [[UINavigationController alloc] initWithRootViewController:ui];
	[self presentViewController:navVC animated:YES completion:nil];
}

- (void)showLocationSelector {
	LocationSelector *ui = [LocationSelector new];
	UINavigationController *navVC = [[UINavigationController alloc] initWithRootViewController:ui];
	[self presentViewController:navVC animated:YES completion:nil];
}

- (void)clearFilePickerFixCache {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:TGLoc(@"CACHE_CLEAR_WARNING_TITLE")
                                                                   message:TGLoc(@"CACHE_CLEAR_WARNING_MESSAGE")
                                                            preferredStyle:UIAlertControllerStyleAlert];

    UIAlertAction *okAction = [UIAlertAction actionWithTitle:TGLoc(@"OK")
                                                       style:UIAlertActionStyleDestructive
                                                     handler:^(UIAlertAction *action) {
        NSString *uglyFixDirectory = [NSTemporaryDirectory() stringByAppendingPathComponent:@"TGExtraFileFixUsingSomeUglyHacks"];

        NSError *error = nil;
        [[NSFileManager defaultManager] removeItemAtPath:uglyFixDirectory error:&error];

        if (error) {
            NSLog(@"Failed to remove cache directory: %@", error.localizedDescription);
        } else {
            NSLog(@"Successfully cleared cache: %@", uglyFixDirectory);
        }

		self.cacheSize = @"Cleared";

        // Reload section or row as needed
        dispatch_async(dispatch_get_main_queue(), ^{
            NSIndexSet *section = [NSIndexSet indexSetWithIndex:[self displaySection:FILE_FIXER]];
            [self.tableView reloadSections:section withRowAnimation:UITableViewRowAnimationAutomatic];
        });
    }];

    UIAlertAction *cancelAction = [UIAlertAction actionWithTitle:TGLoc(@"CANCEL")
                                                           style:UIAlertActionStyleCancel
                                                         handler:nil];

    [alert addAction:cancelAction];
    [alert addAction:okAction];

    [self presentViewController:alert animated:YES completion:nil];
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self name:@"LanguageChangedNotification" object:nil];

	[[NSNotificationCenter defaultCenter] removeObserver:self name:@"TGExtraLocationChanged" object:nil];
	[[NSNotificationCenter defaultCenter] removeObserver:self name:FGNetworkStateChangedNotification object:nil];

}

@end
