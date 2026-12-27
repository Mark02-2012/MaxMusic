#import "YTMUltimateSettingsController.h"
#import "MaxMusicCardCell.h"
#import "MaxMusicAudioController.h"
#import "../Integrated/MaxMusicIntegrated.h"
#import "../Integrated/RYMD/RYMDSettingsController.h"
#import <objc/message.h>

// Implemented in Integrated/VolumeBoost/VolumeBoost.x
extern void MaxMusicVolumeBoostDidChangeEnabled(BOOL enabled);

@implementation YTMUltimateSettingsController

- (void)viewDidLoad {
    [super viewDidLoad];

    UIBarButtonItem *closeButton = [[UIBarButtonItem alloc] initWithImage:[UIImage systemImageNamed:@"xmark"]
                                                                    style:UIBarButtonItemStylePlain
                                                                   target:self
                                                                   action:@selector(closeButtonTapped:)]; 

    UIBarButtonItem *applyButton = [[UIBarButtonItem alloc] initWithImage:[UIImage systemImageNamed:@"checkmark"]
                                                                    style:UIBarButtonItemStylePlain
                                                                   target:self
                                                                   action:@selector(applyButtonTapped:)]; 

    self.navigationItem.leftBarButtonItem = closeButton;
    self.navigationItem.rightBarButtonItem = applyButton;
    self.navigationController.navigationBar.tintColor = [UIColor colorWithRed:1.0 green:0.22 blue:0.31 alpha:1.0];
    self.navigationController.navigationBar.titleTextAttributes = @{
        NSForegroundColorAttributeName: [UIColor whiteColor],
        NSFontAttributeName: [UIFont systemFontOfSize:17 weight:UIFontWeightSemibold]
    };

    self.tableView = [[UITableView alloc] initWithFrame:CGRectZero style:UITableViewStylePlain];
    self.tableView.translatesAutoresizingMaskIntoConstraints = NO;
    self.tableView.dataSource = self;
    self.tableView.delegate = self;
    self.view.backgroundColor = [UIColor colorWithRed:8/255.0 green:8/255.0 blue:10/255.0 alpha:1.0];
    self.tableView.backgroundColor = self.view.backgroundColor;
    self.tableView.separatorStyle = UITableViewCellSeparatorStyleNone;
    SEL sectionHeaderPaddingSetter = NSSelectorFromString(@"setSectionHeaderTopPadding:");
    if ([self.tableView respondsToSelector:sectionHeaderPaddingSetter]) {
        typedef void (*MaxMusicSectionHeaderPaddingSetter)(id, SEL, CGFloat);
        ((MaxMusicSectionHeaderPaddingSetter)objc_msgSend)(self.tableView, sectionHeaderPaddingSetter, 14.0);
    }
    self.tableView.tintColor = [UIColor colorWithRed:1.0 green:0.22 blue:0.31 alpha:1.0];
    [self.view addSubview:self.tableView];


    [NSLayoutConstraint activateConstraints:@[
        [self.tableView.centerXAnchor constraintEqualToAnchor:self.view.centerXAnchor],
        [self.tableView.centerYAnchor constraintEqualToAnchor:self.view.centerYAnchor],
        [self.tableView.widthAnchor constraintEqualToAnchor:self.view.widthAnchor],
        [self.tableView.heightAnchor constraintEqualToAnchor:self.view.heightAnchor]
    ]];

    //Init isEnabled for first time
    NSMutableDictionary *YTMUltimateDict = [NSMutableDictionary dictionaryWithDictionary:[[NSUserDefaults standardUserDefaults] dictionaryForKey:@"YTMUltimate"]];
    if (!YTMUltimateDict[@"YTMUltimateIsEnabled"]) {
        [YTMUltimateDict setObject:@(1) forKey:@"YTMUltimateIsEnabled"];
        [[NSUserDefaults standardUserDefaults] setObject:YTMUltimateDict forKey:@"YTMUltimate"];
    }

}

#pragma mark - Table view stuff
- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self.tableView reloadData];
}

- (CGFloat)tableView:(UITableView *)tableView heightForRowAtIndexPath:(NSIndexPath *)indexPath {
    switch (indexPath.section) {
        case 0: return 74;
        case 1: return 78;
        case 2: return 78;
        case 3: return 74;
        case 4: return 80;
        default: return 60;
    }
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return 5;
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    switch (section) {
        case 0: return LOC(@"MM_GENERAL").localizedUppercaseString;
        case 1: return LOC(@"MM_PERSONALIZE").localizedUppercaseString;
        case 2: return LOC(@"MM_INTEGRATED_TWEAKS").localizedUppercaseString;
        case 3: return LOC(@"MM_STORAGE").localizedUppercaseString;
        case 4: return LOC(@"LINKS").localizedUppercaseString;
        default: return nil;
    }
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    if (section == 0) {
        return LOC(@"RESTART_FOOTER");
    } if (section == 2) {
        return LOC(@"MM_INTEGRATED_FOOTER");
    } if (section == 4) {
        NSDictionary *infoDictionary = [[NSBundle mainBundle] infoDictionary];
        NSString *appVersion = infoDictionary[@"CFBundleShortVersionString"];
        return [NSString stringWithFormat:@"\nYouTube Music: v%@\nMaxMusic: v1.5", appVersion];
    }

    return nil;
}

- (void)tableView:(UITableView *)tableView willDisplayFooterView:(UIView *)view forSection:(NSInteger)section {
    if (section == 4) {
        UITableViewHeaderFooterView *footer = (UITableViewHeaderFooterView *)view;
        footer.textLabel.textAlignment = NSTextAlignmentCenter;
    }
}

- (void)tableView:(UITableView *)tableView willDisplayHeaderView:(UIView *)view forSection:(NSInteger)section {
    UITableViewHeaderFooterView *header = (UITableViewHeaderFooterView *)view;
    header.textLabel.textColor = [[UIColor whiteColor] colorWithAlphaComponent:0.52];
    header.textLabel.font = [UIFont systemFontOfSize:11 weight:UIFontWeightBold];
    header.textLabel.numberOfLines = 1;
    header.textLabel.adjustsFontSizeToFitWidth = YES;
    header.textLabel.minimumScaleFactor = 0.55;
    header.textLabel.lineBreakMode = NSLineBreakByClipping;
    header.textLabel.baselineAdjustment = UIBaselineAdjustmentAlignCenters;
    if (header.textLabel.text.length > 0) {
        header.textLabel.attributedText = [[NSAttributedString alloc] initWithString:header.textLabel.text attributes:@{
            NSFontAttributeName: header.textLabel.font,
            NSForegroundColorAttributeName: header.textLabel.textColor,
            NSKernAttributeName: @0.6
        }];
    }
}

- (void)styleCell:(UITableViewCell *)cell accentColor:(UIColor *)accentColor assetImage:(BOOL)assetImage {
    cell.backgroundColor = UIColor.clearColor;
    cell.contentView.backgroundColor = UIColor.clearColor;
    cell.layoutMargins = UIEdgeInsetsMake(0, 20, 0, 20);
    cell.preservesSuperviewLayoutMargins = NO;
    cell.textLabel.font = [UIFont systemFontOfSize:15 weight:UIFontWeightSemibold];
    if (cell.textLabel.textColor == nil || [cell.textLabel.textColor isEqual:[UIColor labelColor]]) {
        cell.textLabel.textColor = [UIColor colorWithWhite:1.0 alpha:0.92];
    }
    cell.detailTextLabel.font = [UIFont systemFontOfSize:12 weight:UIFontWeightRegular];
    cell.detailTextLabel.textColor = [[UIColor whiteColor] colorWithAlphaComponent:0.58];
    cell.tintColor = accentColor ?: [UIColor colorWithRed:1.0 green:0.22 blue:0.31 alpha:1.0];

    cell.backgroundView = [MaxMusicCardCell cardBackgroundViewWithInsets:UIEdgeInsetsMake(5, 0, 5, 0)
                                                             cornerRadius:14.0
                                                            fallbackColor:[UIColor colorWithWhite:1.0 alpha:0.055]
                                                           glassTintColor:nil
                                                              borderColor:[UIColor colorWithWhite:1.0 alpha:0.075]];
    cell.selectedBackgroundView = [MaxMusicCardCell cardBackgroundViewWithInsets:UIEdgeInsetsMake(5, 0, 5, 0)
                                                                    cornerRadius:14.0
                                                                   fallbackColor:[UIColor colorWithRed:1.0 green:0.18 blue:0.27 alpha:0.14]
                                                                  glassTintColor:[UIColor colorWithRed:1.0 green:0.18 blue:0.27 alpha:0.18]
                                                                     borderColor:[UIColor colorWithRed:1.0 green:0.30 blue:0.38 alpha:0.28]];

    if (!assetImage) {
        UIColor *iconAccent = accentColor ?: [UIColor colorWithRed:1.0 green:0.22 blue:0.31 alpha:1.0];
        cell.imageView.tintColor = iconAccent;
        cell.imageView.backgroundColor = [iconAccent colorWithAlphaComponent:0.12];
        cell.imageView.layer.cornerRadius = 9;
        cell.imageView.clipsToBounds = YES;
    }
}
- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section{
    switch (section) {
        case 0:
            return 1;
        case 1:
            return 6;
        case 2:
            return 3;
        case 3:
            return 1;
        case 4:
            return 3;
        default:
            return 0;
    }
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"cell"];
    if (cell == nil) {
        cell = [[MaxMusicCardCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"cell"];
    }

    else {
        for (UIView *subview in cell.contentView.subviews) {
            [subview removeFromSuperview];
        }
    }

    NSMutableDictionary *YTMUltimateDict = [NSMutableDictionary dictionaryWithDictionary:[[NSUserDefaults standardUserDefaults] dictionaryForKey:@"YTMUltimate"]];

    if (indexPath.section == 0) {
        cell = [[MaxMusicCardCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"masterSection"];

        cell.textLabel.text = LOC(@"ENABLED");
        cell.textLabel.adjustsFontSizeToFitWidth = YES;
        cell.textLabel.textColor = [UIColor colorWithRed:230/255.0 green:75/255.0 blue:75/255.0 alpha:255/255.0];
        cell.imageView.image = [UIImage systemImageNamed:@"power"];
        cell.imageView.tintColor = [UIColor colorWithRed:230/255.0 green:75/255.0 blue:75/255.0 alpha:255/255.0];

        ABCSwitch *masterSwitch = [[NSClassFromString(@"ABCSwitch") alloc] init];
        masterSwitch.onTintColor = [UIColor colorWithRed:230/255.0 green:75/255.0 blue:75/255.0 alpha:255/255.0];
        [masterSwitch addTarget:self action:@selector(toggleMasterSwitch:) forControlEvents:UIControlEventValueChanged];
        masterSwitch.on = [YTMUltimateDict[@"YTMUltimateIsEnabled"] boolValue];
        cell.accessoryView = masterSwitch;
        [self styleCell:cell accentColor:[UIColor colorWithRed:1.0 green:0.22 blue:0.31 alpha:1.0] assetImage:NO];

        return cell;
    }

    if (indexPath.section == 1) {
        cell = [[MaxMusicCardCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"settingsSection"];

        NSArray *settingsData = @[
            @{@"title": LOC(@"PREMIUM_SETTINGS"), @"image": @"flame"},
            @{@"title": LOC(@"PLAYER_SETTINGS"), @"image": @"play.rectangle"},
            @{@"title": LOC(@"THEME_SETTINGS"), @"image": @"paintbrush"},
            @{@"title": LOC(@"NAVBAR_SETTINGS"), @"image": @"sidebar.trailing"},
            @{@"title": LOC(@"TABBAR_SETTINGS"), @"image": @"dock.rectangle"},
            @{@"title": LOC(@"MM_AUDIO_SB"), @"image": @"slider.horizontal.3"}
        ];

        NSDictionary *settingData = settingsData[indexPath.row];

        cell.textLabel.text = settingData[@"title"];
        cell.detailTextLabel.numberOfLines = 0;
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        cell.imageView.image = [UIImage systemImageNamed:settingData[@"image"]];
        [self styleCell:cell accentColor:[UIColor colorWithRed:1.0 green:0.22 blue:0.31 alpha:1.0] assetImage:NO];

        return cell;
    }

    if (indexPath.section == 2) {
        cell = [[MaxMusicCardCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"integratedSection"];

        NSArray *integratedData = @[
            @{@"title": @"VolumeBoostYT", @"desc": LOC(@"MM_VOLUMEBOOST_DESC"), @"image": @"speaker.wave.3", @"key": MMIntegratedVolumeBoostKey},
            @{@"title": @"YouMusicPiP", @"desc": LOC(@"MM_PIP_DESC"), @"image": @"pip", @"key": MMIntegratedYouMusicPiPKey},
            @{@"title": @"Return YouTube Music Dislike", @"desc": LOC(@"MM_RYMD_DESC"), @"image": @"hand.thumbsdown"}
        ];
        NSDictionary *integrated = integratedData[indexPath.row];

        cell.textLabel.text = integrated[@"title"];
        cell.textLabel.adjustsFontSizeToFitWidth = YES;
        cell.detailTextLabel.text = integrated[@"desc"];
        cell.detailTextLabel.numberOfLines = 0;
        cell.imageView.image = [UIImage systemImageNamed:integrated[@"image"]];

        if (integrated[@"key"] != nil) {
            ABCSwitch *integratedSwitch = [[NSClassFromString(@"ABCSwitch") alloc] init];
            integratedSwitch.onTintColor = [UIColor colorWithRed:230/255.0 green:75/255.0 blue:75/255.0 alpha:255/255.0];
            [integratedSwitch addTarget:self action:@selector(toggleIntegratedSwitch:) forControlEvents:UIControlEventValueChanged];
            integratedSwitch.tag = indexPath.row;
            // Integrated tweaks are on until the user turns them off.
            id stored = YTMUltimateDict[integrated[@"key"]];
            integratedSwitch.on = stored == nil ? YES : [stored boolValue];
            cell.accessoryView = integratedSwitch;
        } else {
            // RYMD keeps its own full settings page.
            cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        }
        [self styleCell:cell accentColor:[UIColor colorWithRed:1.0 green:0.22 blue:0.31 alpha:1.0] assetImage:NO];

        return cell;
    }

    if (indexPath.section == 3) {
        cell = [[MaxMusicCardCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"cacheSection"];

        cell.textLabel.text = LOC(@"CLEAR_CACHE");

        UILabel *cache = [[UILabel alloc] init];
        cache.text = [self getCacheSize];
        cache.textColor = [UIColor secondaryLabelColor];
        cache.font = [UIFont systemFontOfSize:16];
        cache.textAlignment = NSTextAlignmentRight;
        [cache sizeToFit];

        cell.accessoryView = cache;
        cell.imageView.image = [UIImage systemImageNamed:@"trash"];
        cell.imageView.tintColor = [UIColor colorWithRed:1.0 green:0.22 blue:0.31 alpha:1.0];
        [self styleCell:cell accentColor:[UIColor colorWithRed:1.0 green:0.22 blue:0.31 alpha:1.0] assetImage:NO];

        return cell;
    }

    if (indexPath.section == 4) {
        cell = [[MaxMusicCardCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"linkSection"];

        NSArray *settingsData = @[
            @{@"text": @"GitHub · Mark02-2012", @"detail": LOC(@"MM_LINK_PROFILE_DESC"), @"image": @"person.crop.circle.fill"},
            @{@"text": LOC(@"MM_LINK_REPO"), @"detail": LOC(@"MM_LINK_REPO_DESC"), @"image": @"chevron.left.forwardslash.chevron.right"},
            @{@"text": LOC(@"MM_LINK_TELEGRAM"), @"detail": @"@Mark02workshop_official", @"image": @"paperplane.fill"}
        ];

        NSDictionary *settingData = settingsData[indexPath.row];

        cell.textLabel.text = settingData[@"text"];
        cell.textLabel.textColor = [UIColor colorWithRed:1.0 green:0.48 blue:0.55 alpha:1.0];
        cell.textLabel.adjustsFontSizeToFitWidth = YES;
        cell.detailTextLabel.text = settingData[@"detail"];
        cell.detailTextLabel.numberOfLines = 0;

        cell.imageView.image = [UIImage systemImageNamed:settingData[@"image"]];
        cell.imageView.tintColor = [UIColor colorWithRed:1.0 green:0.32 blue:0.40 alpha:1.0];
        cell.detailTextLabel.textColor = [UIColor secondaryLabelColor];
        [self styleCell:cell accentColor:[UIColor colorWithRed:1.0 green:0.22 blue:0.31 alpha:1.0] assetImage:NO];
        cell.textLabel.textColor = [UIColor colorWithRed:1.0 green:0.48 blue:0.55 alpha:1.0];

        return cell;
    }

    return cell;
}

- (NSString *)getCacheSize {
    NSString *cachePath = NSSearchPathForDirectoriesInDomains(NSCachesDirectory, NSUserDomainMask, YES).firstObject;
    NSArray *filesArray = [[NSFileManager defaultManager] subpathsOfDirectoryAtPath:cachePath error:nil];

    unsigned long long int folderSize = 0;
    for (NSString *fileName in filesArray) {
        NSString *filePath = [cachePath stringByAppendingPathComponent:fileName];
        NSDictionary *fileAttributes = [[NSFileManager defaultManager] attributesOfItemAtPath:filePath error:nil];
        folderSize += [fileAttributes fileSize];
    }

    NSByteCountFormatter *formatter = [[NSByteCountFormatter alloc] init];
    formatter.countStyle = NSByteCountFormatterCountStyleFile;

    return [formatter stringFromByteCount:folderSize];
}

#pragma mark - UITableViewDelegate
- (BOOL)tableView:(UITableView *)tableView shouldHighlightRowAtIndexPath:(NSIndexPath *)indexPath {
    if (indexPath.section == 0) return NO;
    // The two switch rows of INTEGRATED TWEAKS are not tappable cards; RYMD (row 2) opens its page.
    if (indexPath.section == 2 && indexPath.row < 2) return NO;
    return YES;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    if (indexPath.section == 1) {
        NSArray *controllers = @[[PremiumSettingsController class],
                                 [PlayerSettingsController class],
                                 [ThemeSettingsController class],
                                 [NavBarSettingsController class],
                                 [OtherSettingsController class],
                                 [MaxMusicAudioController class]];

        if (indexPath.row >= 0 && indexPath.row < controllers.count) {
            UIViewController *controller = [[controllers[indexPath.row] alloc] init];
            [self.navigationController pushViewController:controller animated:YES];
        }
    }

    if (indexPath.section == 2 && indexPath.row == 2) {
        RYMDSettingsController *rymdController = [[RYMDSettingsController alloc] init];
        [self.navigationController pushViewController:rymdController animated:YES];
    }

    if (indexPath.section == 3 && indexPath.row == 0) {
        UIActivityIndicatorView *activityIndicator = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
        activityIndicator.color = [UIColor labelColor];
        [activityIndicator startAnimating];
        UITableViewCell *cell = [tableView cellForRowAtIndexPath:indexPath];
        cell.accessoryView = activityIndicator;

        dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
            NSString *cachePath = NSSearchPathForDirectoriesInDomains(NSCachesDirectory, NSUserDomainMask, YES).firstObject;
            [[NSFileManager defaultManager] removeItemAtPath:cachePath error:nil];

            dispatch_async(dispatch_get_main_queue(), ^{
                [self.tableView reloadRowsAtIndexPaths:@[[NSIndexPath indexPathForRow:0 inSection:3]] withRowAnimation:UITableViewRowAnimationNone];
            });
        });
    }

    if (indexPath.section == 4) {
        NSArray *urls = @[@"https://github.com/Mark02-2012",
                        @"https://github.com/Mark02-2012/MaxMusic",
                        @"https://t.me/Mark02workshop_official"];

        if (indexPath.row >= 0 && indexPath.row < urls.count) {
            NSURL *url = [NSURL URLWithString:urls[indexPath.row]];
            if ([[UIApplication sharedApplication] canOpenURL:url]) {
                [[UIApplication sharedApplication] openURL:url options:@{} completionHandler:nil];
            }
        }
    }

    [tableView deselectRowAtIndexPath:indexPath animated:YES];
}

#pragma mark - Nav bar stuff
- (NSString *)title {
    return @"MaxMusic";
}

- (void)closeButtonTapped:(id)sender {
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (void)applyButtonTapped:(id)sender {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:LOC(@"WARNING") message:LOC(@"APPLY_MESSAGE") preferredStyle:UIAlertControllerStyleAlert];

    [alert addAction:[UIAlertAction actionWithTitle:LOC(@"CANCEL") style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
    }]];

    [alert addAction:[UIAlertAction actionWithTitle:LOC(@"YES") style:UIAlertActionStyleDestructive handler:^(UIAlertAction *action) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [[UIApplication sharedApplication] performSelector:@selector(suspend)];
            [NSThread sleepForTimeInterval:1.0];
            exit(0);
        });
    }]];

    [self presentViewController:alert animated:YES completion:nil];
}

- (void)toggleIntegratedSwitch:(UISwitch *)sender {
    NSArray *keys = @[MMIntegratedVolumeBoostKey, MMIntegratedYouMusicPiPKey];
    if (sender.tag < 0 || sender.tag >= (NSInteger)keys.count) return;

    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    NSMutableDictionary *YTMUltimateDict = [NSMutableDictionary dictionaryWithDictionary:[defaults dictionaryForKey:@"YTMUltimate"]];
    [YTMUltimateDict setObject:@([sender isOn]) forKey:keys[sender.tag]];
    [defaults setObject:YTMUltimateDict forKey:@"YTMUltimate"];

    // VolumeBoostYT must drop any active boost right away when it is switched off.
    if (sender.tag == 0) MaxMusicVolumeBoostDidChangeEnabled([sender isOn]);
}

- (void)toggleMasterSwitch:(UISwitch *)sender {
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    NSMutableDictionary *twitchDvnDict = [NSMutableDictionary dictionaryWithDictionary:[defaults dictionaryForKey:@"YTMUltimate"]];

    [twitchDvnDict setObject:@([sender isOn]) forKey:@"YTMUltimateIsEnabled"];
    [defaults setObject:twitchDvnDict forKey:@"YTMUltimate"];
}

@end
