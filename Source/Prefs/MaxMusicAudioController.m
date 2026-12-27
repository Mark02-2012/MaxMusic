#import "MaxMusicAudioController.h"
#import "../Headers/Localization.h"

@implementation MaxMusicAudioController

- (instancetype)init {
    return [super initWithStyle:UITableViewStyleInsetGrouped];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = LOC([self mm_isSheet] ? @"MM_AUDIO_SETTINGS" : @"MM_AUDIO_SB");
    self.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    // Opened as a sheet from the player: add a close button.
    if ([self mm_isSheet]) {
        self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc]
            initWithBarButtonSystemItem:UIBarButtonSystemItemDone target:self action:@selector(mm_close)];
    }
}

// Opened from the player (effects only) or pushed from the MaxMusic settings (the other options).
- (BOOL)mm_isSheet {
    return self.navigationController.viewControllers.firstObject == self;
}

- (void)mm_close {
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return [self mm_isSheet] ? 3 : 2;
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    return [self mm_isSheet] ? LOC(@"MM_EFFECTS_FOOTER") : nil;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    NSInteger row = [self mm_isSheet] ? indexPath.row + 2 : indexPath.row;
    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:nil];
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    cell.textLabel.numberOfLines = 0;
    cell.detailTextLabel.numberOfLines = 0;
    cell.detailTextLabel.textColor = UIColor.secondaryLabelColor;
    NSDictionary *prefs = [[NSUserDefaults standardUserDefaults] dictionaryForKey:@"YTMUltimate"];
    NSArray *titles = @[@"MM_AUDIO_ONLY", @"MM_SB_PODCASTS", @"MM_SPEED", @"MM_BASS", @"MM_REVERB"];
    NSArray *keys = @[@"audioOnlyMode", @"sponsorBlockPodcasts", @"audioSpeed", @"audioBass", @"audioReverb"];
    cell.textLabel.text = LOC(titles[row]);

    if (row < 2) {
        cell.detailTextLabel.text = LOC(row == 0 ? @"MM_AUDIO_ONLY_DESC" : @"MM_SB_PODCASTS_DESC");
        UISwitch *toggle = [[UISwitch alloc] init];
        toggle.tag = row;
        toggle.on = [prefs[keys[row]] boolValue];
        [toggle addTarget:self action:@selector(valueChanged:) forControlEvents:UIControlEventValueChanged];
        cell.accessoryView = toggle;
    } else {
        NSArray *items = row == 2 ? @[@"1x", @"0.9x", @"0.8x", @"1.25x"]
                                            : @[LOC(@"MM_OFF"), LOC(@"MM_LOW"), LOC(@"MM_HIGH")];
        UISegmentedControl *control = [[UISegmentedControl alloc] initWithItems:items];
        control.tag = row;
        control.selectedSegmentIndex = [prefs[keys[row]] integerValue];
        [control addTarget:self action:@selector(valueChanged:) forControlEvents:UIControlEventValueChanged];
        cell.accessoryView = control;
    }
    return cell;
}

- (void)valueChanged:(UIControl *)sender {
    NSArray *keys = @[@"audioOnlyMode", @"sponsorBlockPodcasts", @"audioSpeed", @"audioBass", @"audioReverb"];
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    NSMutableDictionary *prefs = [NSMutableDictionary dictionaryWithDictionary:[defaults dictionaryForKey:@"YTMUltimate"]];
    prefs[keys[sender.tag]] = [sender isKindOfClass:UISwitch.class]
        ? @(((UISwitch *)sender).isOn) : @(((UISegmentedControl *)sender).selectedSegmentIndex);
    [defaults setObject:prefs forKey:@"YTMUltimate"];
    [[NSNotificationCenter defaultCenter] postNotificationName:@"MaxMusicAudioEffectsChanged" object:nil];
}

@end
