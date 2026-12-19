#import "ThemeSettingsController.h"
#import "MaxMusicCardCell.h"

@implementation ThemeSettingsController

- (void)viewDidLoad {
    [super viewDidLoad];

    self.title = LOC(@"THEME_SETTINGS");
    self.tableView = [[UITableView alloc] initWithFrame:CGRectZero style:UITableViewStyleInsetGrouped];
    self.tableView.translatesAutoresizingMaskIntoConstraints = NO;
    self.tableView.dataSource = self;
    self.tableView.delegate = self;
    [self.view addSubview:self.tableView];
    
    [NSLayoutConstraint activateConstraints:@[
        [self.tableView.centerXAnchor constraintEqualToAnchor:self.view.centerXAnchor],
        [self.tableView.centerYAnchor constraintEqualToAnchor:self.view.centerYAnchor],
        [self.tableView.widthAnchor constraintEqualToAnchor:self.view.widthAnchor],
        [self.tableView.heightAnchor constraintEqualToAnchor:self.view.heightAnchor]
    ]];
}

#pragma mark - Table view stuff
- (CGFloat)tableView:(UITableView *)tableView heightForRowAtIndexPath:(NSIndexPath *)indexPath {
    return UITableViewAutomaticDimension;
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return 1;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return 4;
}

-(UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath{
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"cell"];

    if (cell == nil) {
        cell = [[MaxMusicCardCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"cell"];
    }

    NSMutableDictionary *YTMUltimateDict = [NSMutableDictionary dictionaryWithDictionary:[[NSUserDefaults standardUserDefaults] dictionaryForKey:@"YTMUltimate"]];

    if (indexPath.section == 0) {
        cell = [[MaxMusicCardCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"cell1"];
        
        NSArray *settingsData = @[
            @{@"title": LOC(@"OLED_DARK_THEME"), @"desc": LOC(@"OLED_DARK_THEME_DESC"), @"key": @"oledTheme"},
            @{@"title": LOC(@"OLED_DARK_KEYBOARD"), @"desc": LOC(@"OLED_DARK_KEYBOARD_DESC"), @"key": @"oledKeyboard"},
            @{@"title": LOC(@"LOW_CONTRAST"), @"desc": LOC(@"LOW_CONTRAST_DESC"), @"key": @"lowContrast"},
            @{@"title": @"Liquid Glass", @"desc": @"Apple Liquid Glass material (iOS 26+)", @"key": @"liquidGlass"}
        ];

        NSDictionary *data = settingsData[indexPath.row];

        cell.textLabel.text = data[@"title"];
        cell.textLabel.adjustsFontSizeToFitWidth = YES;
        cell.detailTextLabel.text = data[@"desc"];
        cell.detailTextLabel.numberOfLines = 0;
        cell.detailTextLabel.textColor = [UIColor secondaryLabelColor];

        ABCSwitch *switchControl = [[NSClassFromString(@"ABCSwitch") alloc] init];
        switchControl.onTintColor = [UIColor colorWithRed:30.0/255.0 green:150.0/255.0 blue:245.0/255.0 alpha:1.0];
        [switchControl addTarget:self action:@selector(toggleSwitch:) forControlEvents:UIControlEventValueChanged];
        switchControl.tag = indexPath.row;
        BOOL storedValue = [YTMUltimateDict[data[@"key"]] boolValue];
        if ([data[@"key"] isEqualToString:@"liquidGlass"]) {
            Class glassClass = NSClassFromString(@"UIGlassEffect");
            BOOL supportsLiquidGlass = glassClass && [glassClass respondsToSelector:NSSelectorFromString(@"effectWithStyle:")];
            switchControl.enabled = supportsLiquidGlass;
            switchControl.on = storedValue && supportsLiquidGlass;
            if (!supportsLiquidGlass) {
                cell.detailTextLabel.text = @"Requires iOS 26 or newer.";
            }
        } else {
            switchControl.on = storedValue;
        }
        cell.accessoryView = switchControl;
        cell.backgroundColor = UIColor.clearColor;
        cell.contentView.backgroundColor = UIColor.clearColor;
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
    }

    return cell;
}

- (BOOL)tableView:(UITableView *)tableView shouldHighlightRowAtIndexPath:(NSIndexPath *)indexPath {
    return NO;
}

- (void)toggleSwitch:(UISwitch *)sender {
    NSArray *settingsData = @[
        @{@"key": @"oledTheme"},
        @{@"key": @"oledKeyboard"},
        @{@"key": @"lowContrast"},
        @{@"key": @"liquidGlass"}
    ];

    NSDictionary *data = settingsData[sender.tag];
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    NSMutableDictionary *YTMUltimateDict = [NSMutableDictionary dictionaryWithDictionary:[defaults dictionaryForKey:@"YTMUltimate"]];

    [YTMUltimateDict setObject:@([sender isOn]) forKey:data[@"key"]];
    [defaults setObject:YTMUltimateDict forKey:@"YTMUltimate"];
    if ([data[@"key"] isEqualToString:@"liquidGlass"]) {
        [[NSNotificationCenter defaultCenter] postNotificationName:@"MaxMusicLiquidGlassChanged" object:nil];
        [self.tableView reloadData];
    }
}

@end
