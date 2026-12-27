#import "YTMDownloads.h"
#import "MaxMusicCardCell.h"
#import "../Player/YTMOfflinePlayerManager.h"
#import "../Player/YTMOfflinePlayerViewController.h"
#import "../Utils/YTMDownloadMetadata.h"

@interface UIViewController (YTMNativePlayer)
+ (void)ytm_playVideoWithID:(NSString *)videoId fromSender:(id)sender;
@end

@interface MaxMusicDownloadsSegmentedControl : UISegmentedControl
@end

@implementation MaxMusicDownloadsSegmentedControl
@end

@interface YTMDownloads ()
@end

@implementation YTMDownloads

- (void)viewDidLoad {
    [super viewDidLoad];

    self.selectedAudioFiles = [NSMutableSet set];

    self.tableView = [[UITableView alloc] initWithFrame:CGRectZero style:UITableViewStylePlain];
    self.tableView.translatesAutoresizingMaskIntoConstraints = NO;
    self.tableView.dataSource = self;
    self.tableView.delegate = self;
    self.view.backgroundColor = [UIColor colorWithRed:8/255.0 green:8/255.0 blue:10/255.0 alpha:1.0];
    self.tableView.backgroundColor = self.view.backgroundColor;
    self.tableView.separatorStyle = UITableViewCellSeparatorStyleNone;
    self.tableView.contentInset = UIEdgeInsetsMake(6, 0, 10, 0);
    [self.view addSubview:self.tableView];

    // Segmented control for All Tracks vs Playlists
    self.segmentedControl = [[MaxMusicDownloadsSegmentedControl alloc] initWithItems:@[LOC(@"MM_ALL_TRACKS"), LOC(@"MM_PLAYLISTS")]];
    self.segmentedControl.selectedSegmentIndex = 0;
    [self.segmentedControl addTarget:self action:@selector(segmentChanged:) forControlEvents:UIControlEventValueChanged];
    
    UIView *headerView = [[UIView alloc] initWithFrame:CGRectMake(0, 0, self.view.frame.size.width, 168)];
    headerView.backgroundColor = [UIColor colorWithRed:8/255.0 green:8/255.0 blue:10/255.0 alpha:1.0];
    self.segmentedControl.frame = CGRectMake(16, 12, self.view.frame.size.width - 72, 38);
    self.segmentedControl.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    [headerView addSubview:self.segmentedControl];

    // Put the trash button in the table's visible header, beside the filter.
    self.deleteSelectionButton = [UIButton buttonWithType:UIButtonTypeSystem];
    self.deleteSelectionButton.frame = CGRectMake(MAX(0, self.view.frame.size.width - 48), 18, 36, 36);
    self.deleteSelectionButton.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin;
    [self.deleteSelectionButton setImage:[UIImage systemImageNamed:@"trash.fill"] forState:UIControlStateNormal];
    self.deleteSelectionButton.tintColor = [UIColor colorWithRed:1.0 green:0.36 blue:0.43 alpha:1.0];
    self.deleteSelectionButton.backgroundColor = [UIColor colorWithRed:1.0 green:0.18 blue:0.27 alpha:0.14];
    self.deleteSelectionButton.layer.cornerRadius = 18;
    [self.deleteSelectionButton addTarget:self action:@selector(didTapDeleteSelectionButton) forControlEvents:UIControlEventTouchUpInside];
    [headerView addSubview:self.deleteSelectionButton];

    // Import songs stored on the device (Files app), not only the ones downloaded here.
    UIButton *importButton = [UIButton buttonWithType:UIButtonTypeSystem];
    importButton.tag = 9001;
    importButton.frame = CGRectMake(16, 114, MAX(0, self.view.frame.size.width - 32), 42);
    importButton.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    importButton.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.055];
    importButton.layer.cornerRadius = 14;
    [importButton setTitle:[@"  " stringByAppendingString:LOC(@"MM_IMPORT")] forState:UIControlStateNormal];
    importButton.titleLabel.font = [UIFont systemFontOfSize:14 weight:UIFontWeightSemibold];
    importButton.titleLabel.adjustsFontSizeToFitWidth = YES;
    [importButton setImage:[UIImage systemImageNamed:@"folder.badge.plus"] forState:UIControlStateNormal];
    importButton.tintColor = UIColor.whiteColor;
    importButton.accessibilityLabel = LOC(@"MM_IMPORT");
    [importButton addTarget:self action:@selector(didTapImportButton) forControlEvents:UIControlEventTouchUpInside];
    [headerView addSubview:importButton];

    self.trackSearchField = [[UITextField alloc] initWithFrame:CGRectMake(16, 62, MAX(0, self.view.frame.size.width - 32), 42)];
    self.trackSearchField.placeholder = LOC(@"MM_SEARCH_TRACKS");
    self.trackSearchField.textColor = UIColor.whiteColor;
    self.trackSearchField.font = [UIFont systemFontOfSize:14 weight:UIFontWeightMedium];
    self.trackSearchField.clearButtonMode = UITextFieldViewModeWhileEditing;
    self.trackSearchField.autocorrectionType = UITextAutocorrectionTypeNo;
    self.trackSearchField.autocapitalizationType = UITextAutocapitalizationTypeNone;
    self.trackSearchField.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.055];
    self.trackSearchField.layer.cornerRadius = 14;
    self.trackSearchField.layer.borderWidth = 0.5;
    self.trackSearchField.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.10].CGColor;
    self.trackSearchField.attributedPlaceholder = [[NSAttributedString alloc] initWithString:LOC(@"MM_SEARCH_TRACKS") attributes:@{NSForegroundColorAttributeName: [[UIColor whiteColor] colorWithAlphaComponent:0.45]}];
    UIView *searchIconContainer = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 38, 42)];
    UIImageView *searchIcon = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"magnifyingglass"]];
    searchIcon.frame = CGRectMake(13, 13, 16, 16);
    searchIcon.tintColor = [[UIColor whiteColor] colorWithAlphaComponent:0.55];
    [searchIconContainer addSubview:searchIcon];
    self.trackSearchField.leftView = searchIconContainer;
    self.trackSearchField.leftViewMode = UITextFieldViewModeAlways;
    [self.trackSearchField addTarget:self action:@selector(trackSearchChanged:) forControlEvents:UIControlEventEditingChanged];
    [headerView addSubview:self.trackSearchField];
    self.tableView.tableHeaderView = headerView;

    self.miniPlayerView = [[YTMOfflineMiniPlayerView alloc] initWithFrame:CGRectZero];
    self.miniPlayerView.translatesAutoresizingMaskIntoConstraints = NO;
    __weak typeof(self) weakSelf = self;
    self.miniPlayerView.onTapExpandBlock = ^{
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        YTMOfflinePlayerViewController *playerVC = [[YTMOfflinePlayerViewController alloc] init];
        playerVC.modalPresentationStyle = UIModalPresentationFullScreen;
        [strongSelf presentViewController:playerVC animated:YES completion:nil];
    };
    [self.view addSubview:self.miniPlayerView];

    [NSLayoutConstraint activateConstraints:@[
        [self.tableView.topAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.topAnchor constant:54],
        [self.tableView.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [self.tableView.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [self.tableView.bottomAnchor constraintEqualToAnchor:self.miniPlayerView.topAnchor],

        [self.miniPlayerView.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [self.miniPlayerView.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [self.miniPlayerView.bottomAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.bottomAnchor],
        [self.miniPlayerView.heightAnchor constraintEqualToConstant:64]
    ]];

    [self maybeShowEmptyState];
    [self refreshAudioFiles];
    [self updateDeleteSelectionButton];

    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(reloadData) name:@"ReloadDataNotification" object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(onTrackChanged) name:YTMOfflinePlayerTrackDidChangeNotification object:nil];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self refreshAudioFiles];
    [self updateDeleteSelectionButton];
    [self.tableView reloadData];
    if (self.miniPlayerView) {
        [self.miniPlayerView updateState];
    }
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    if (self.tableView.tableHeaderView) {
        UIView *header = self.tableView.tableHeaderView;
        CGFloat width = self.view.bounds.size.width;
        if (width > 0) {
            BOOL showingTracks = self.segmentedControl.selectedSegmentIndex == 0;
            CGFloat headerHeight = showingTracks ? 168 : 72;
            UIView *importButton = [header viewWithTag:9001];
            importButton.frame = CGRectMake(16, 114, width - 32, 42);
            importButton.hidden = !showingTracks;
            header.frame = CGRectMake(0, 0, width, headerHeight);
            self.segmentedControl.frame = CGRectMake(16, 12, width - 72, 38);
            self.deleteSelectionButton.frame = CGRectMake(MAX(0, width - 48), 13, 36, 36);
            self.trackSearchField.frame = CGRectMake(16, 62, width - 32, 42);
            self.trackSearchField.hidden = !showingTracks;
            self.tableView.tableHeaderView = header;
        }
    }
}

- (void)segmentChanged:(UISegmentedControl *)sender {
    self.selectedPlaylistFilter = nil;
    self.trackSearchField.text = @"";
    [self.trackSearchField resignFirstResponder];
    [self.selectedAudioFiles removeAllObjects];
    self.isSelectingAudioFiles = NO;
    [self updateDeleteSelectionButton];
    [self refreshAudioFiles];
    [self.tableView reloadData];
    [self.view setNeedsLayout];
}

- (void)trackSearchChanged:(UITextField *)sender {
    [self.selectedAudioFiles removeAllObjects];
    [self refreshAudioFiles];
    [self.tableView reloadData];
    [self updateDeleteSelectionButton];
}

- (void)updateDeleteSelectionButton {
    BOOL showingTracks = self.segmentedControl.selectedSegmentIndex == 0;
    self.deleteSelectionButton.hidden = !showingTracks;
    self.deleteSelectionButton.tintColor = [UIColor colorWithRed:1.0 green:0.36 blue:0.43 alpha:1.0];
    UIImage *icon = [UIImage systemImageNamed:self.isSelectingAudioFiles ? @"trash.fill" : @"trash"];
    [self.deleteSelectionButton setImage:icon forState:UIControlStateNormal];
    self.deleteSelectionButton.accessibilityLabel = self.isSelectingAudioFiles ? LOC(@"MM_DELETE_SELECTED") : LOC(@"MM_SELECT_TO_DELETE");
}

- (void)didTapDeleteSelectionButton {
    if (self.segmentedControl.selectedSegmentIndex != 0) return;

    if (!self.isSelectingAudioFiles) {
        self.isSelectingAudioFiles = YES;
        [self.selectedAudioFiles removeAllObjects];
        [self updateDeleteSelectionButton];
        [self.tableView reloadData];
        return;
    }

    if (self.selectedAudioFiles.count == 0) {
        UIAlertController *alert = [UIAlertController alertControllerWithTitle:LOC(@"MM_NO_SONGS_SELECTED") message:LOC(@"MM_SELECT_AT_LEAST_ONE") preferredStyle:UIAlertControllerStyleAlert];
        [alert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
            self.isSelectingAudioFiles = NO;
            [self.selectedAudioFiles removeAllObjects];
            [self updateDeleteSelectionButton];
            [self.tableView reloadData];
        }]];
        [self presentViewController:alert animated:YES completion:nil];
        return;
    }

    NSSet *filesToDelete = [self.selectedAudioFiles copy];
    NSURL *documentsURL = [[[NSFileManager defaultManager] URLsForDirectory:NSDocumentDirectory inDomains:NSUserDomainMask] lastObject];
    NSURL *downloadsURL = [documentsURL URLByAppendingPathComponent:@"YTMusicUltimate" isDirectory:YES];
    NSFileManager *fileManager = [NSFileManager defaultManager];

    for (NSString *fileName in filesToDelete) {
        NSURL *audioURL = [downloadsURL URLByAppendingPathComponent:fileName];
        NSString *baseName = [fileName stringByDeletingPathExtension];
        NSURL *artworkURL = [downloadsURL URLByAppendingPathComponent:[baseName stringByAppendingPathExtension:@"png"]];
        [fileManager removeItemAtURL:audioURL error:nil];
        [fileManager removeItemAtURL:artworkURL error:nil];
        [YTMDownloadMetadata removeMetadataForFileName:fileName];
    }

    [self.selectedAudioFiles removeAllObjects];
    self.isSelectingAudioFiles = NO;
    [self updateDeleteSelectionButton];
    [self refreshAudioFiles];
    [self.tableView reloadData];
    [self maybeShowEmptyState];
    [[NSNotificationCenter defaultCenter] postNotificationName:@"ReloadDataNotification" object:nil];
}

- (void)maybeShowEmptyState {
    if (self.audioFiles.count == 0 && self.segmentedControl.selectedSegmentIndex == 0) {
        if (!self.imageView) {
            self.imageView = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"arrow.down.circle.fill"]];
            self.imageView.contentMode = UIViewContentModeScaleAspectFit;
            self.imageView.tintColor = [UIColor colorWithRed:1.0 green:0.24 blue:0.33 alpha:0.9];
            self.imageView.translatesAutoresizingMaskIntoConstraints = NO;
            [self.tableView addSubview:self.imageView];

            self.label = [[UILabel alloc] initWithFrame:CGRectZero];
            self.label.text = LOC(@"MM_EMPTY_LIBRARY");
            self.label.textColor = [[UIColor whiteColor] colorWithAlphaComponent:0.72];
            self.label.numberOfLines = 0;
            self.label.font = [UIFont systemFontOfSize:15 weight:UIFontWeightMedium];
            self.label.textAlignment = NSTextAlignmentCenter;
            self.label.translatesAutoresizingMaskIntoConstraints = NO;
            [self.label sizeToFit];
            [self.tableView addSubview:self.label];

            [NSLayoutConstraint activateConstraints:@[
                [self.imageView.centerXAnchor constraintEqualToAnchor:self.tableView.centerXAnchor],
                [self.imageView.bottomAnchor constraintEqualToAnchor:self.tableView.centerYAnchor constant:-30],
                [self.imageView.widthAnchor constraintEqualToConstant:48],
                [self.imageView.heightAnchor constraintEqualToConstant:48],

                [self.label.centerXAnchor constraintEqualToAnchor:self.tableView.centerXAnchor],
                [self.label.topAnchor constraintEqualToAnchor:self.imageView.bottomAnchor constant:20],
                [self.label.leadingAnchor constraintEqualToAnchor:self.tableView.leadingAnchor constant:20],
                [self.label.trailingAnchor constraintEqualToAnchor:self.tableView.trailingAnchor constant:-20],
            ]];
        }
        self.imageView.hidden = NO;
        NSString *searchText = [self.trackSearchField.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (searchText.length > 0) {
            self.label.text = LOC(@"MM_NO_MATCH");
        } else if (self.selectedPlaylistFilter.length > 0) {
            self.label.text = LOC(@"MM_EMPTY_PLAYLIST");
        } else {
            self.label.text = LOC(@"MM_EMPTY_LIBRARY");
        }
        self.label.hidden = NO;
    } else {
        self.imageView.hidden = YES;
        self.label.hidden = YES;
    }
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (void)reloadData {
    [self refreshAudioFiles];
    [self.tableView reloadData];
}

- (void)onTrackChanged {
    dispatch_async(dispatch_get_main_queue(), ^{
        [self.tableView reloadData];
    });
}

- (void)didTapImportButton {
    UIDocumentPickerViewController *picker = [[UIDocumentPickerViewController alloc] initWithDocumentTypes:@[@"public.audio"]
                                                                                                   inMode:UIDocumentPickerModeImport];
    picker.delegate = (id<UIDocumentPickerDelegate>)self;
    picker.allowsMultipleSelection = YES;
    [self presentViewController:picker animated:YES completion:nil];
}

- (void)documentPicker:(UIDocumentPickerViewController *)controller didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls {
    NSFileManager *manager = [NSFileManager defaultManager];
    NSURL *documentsURL = [[manager URLsForDirectory:NSDocumentDirectory inDomains:NSUserDomainMask] lastObject];
    NSURL *downloadsURL = [documentsURL URLByAppendingPathComponent:@"YTMusicUltimate" isDirectory:YES];
    [manager createDirectoryAtURL:downloadsURL withIntermediateDirectories:YES attributes:nil error:nil];

    for (NSURL *url in urls) {
        BOOL scoped = [url startAccessingSecurityScopedResource];
        // Never overwrite an existing song with the same name.
        NSString *base = url.lastPathComponent.stringByDeletingPathExtension;
        NSString *extension = url.pathExtension.lowercaseString;
        NSURL *target = [downloadsURL URLByAppendingPathComponent:url.lastPathComponent];
        for (NSInteger copy = 2; [manager fileExistsAtPath:target.path]; copy++) {
            target = [downloadsURL URLByAppendingPathComponent:
                [NSString stringWithFormat:@"%@ (%ld).%@", base, (long)copy, extension]];
        }
        [manager copyItemAtURL:url toURL:target error:nil];
        if (scoped) [url stopAccessingSecurityScopedResource];
    }
    [self refreshAudioFiles];
    [self.tableView reloadData];
}

- (void)refreshAudioFiles {
    NSURL *documentsURL = [[[NSFileManager defaultManager] URLsForDirectory:NSDocumentDirectory inDomains:NSUserDomainMask] lastObject];
    NSURL *downloadsURL = [documentsURL URLByAppendingPathComponent:@"YTMusicUltimate"];
    [[NSFileManager defaultManager] createDirectoryAtURL:downloadsURL withIntermediateDirectories:YES attributes:nil error:nil];

    NSError *error;
    NSArray *allFiles = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:downloadsURL.path error:&error];

    if (error) {
        return;
    }

    NSPredicate *m4aPredicate = [NSPredicate predicateWithFormat:@"SELF ENDSWITH[c] '.m4a'"];
    NSPredicate *mp3Predicate = [NSPredicate predicateWithFormat:@"SELF ENDSWITH[c] '.mp3'"];
    NSPredicate *otherPredicate = [NSPredicate predicateWithFormat:@"pathExtension.lowercaseString IN %@", @[@"aac", @"wav", @"flac", @"aif", @"aiff", @"caf"]];
    NSPredicate *predicate = [NSCompoundPredicate orPredicateWithSubpredicates:@[m4aPredicate, mp3Predicate, otherPredicate]];

    NSArray *filtered = [allFiles filteredArrayUsingPredicate:predicate];

    NSArray *candidateFiles = filtered;
    if (self.selectedPlaylistFilter) {
        NSArray *playlistTracks = [YTMDownloadMetadata tracksForPlaylist:self.selectedPlaylistFilter];
        NSMutableArray *matched = [NSMutableArray array];
        for (NSString *track in playlistTracks) {
            for (NSString *file in filtered) {
                if ([file localizedCaseInsensitiveCompare:track] == NSOrderedSame || [file.lastPathComponent localizedCaseInsensitiveCompare:track.lastPathComponent] == NSOrderedSame) {
                    if (![matched containsObject:file]) {
                        [matched addObject:file];
                    }
                    break;
                }
            }
        }
        candidateFiles = matched;
    } else {
        candidateFiles = [filtered sortedArrayUsingComparator:^NSComparisonResult(NSString *leftFile, NSString *rightFile) {
            NSString *leftName = [leftFile stringByDeletingPathExtension];
            NSString *rightName = [rightFile stringByDeletingPathExtension];
            NSArray *leftParts = [leftName componentsSeparatedByString:@" - "];
            NSArray *rightParts = [rightName componentsSeparatedByString:@" - "];
            NSString *leftArtist = leftParts.count > 1 ? leftParts.firstObject : @"";
            NSString *rightArtist = rightParts.count > 1 ? rightParts.firstObject : @"";
            NSComparisonResult artistOrder = [leftArtist localizedCaseInsensitiveCompare:rightArtist];
            if (artistOrder != NSOrderedSame) return artistOrder;
            NSString *leftTitle = leftParts.count > 1 ? [[leftParts subarrayWithRange:NSMakeRange(1, leftParts.count - 1)] componentsJoinedByString:@" - "] : leftName;
            NSString *rightTitle = rightParts.count > 1 ? [[rightParts subarrayWithRange:NSMakeRange(1, rightParts.count - 1)] componentsJoinedByString:@" - "] : rightName;
            return [leftTitle localizedCaseInsensitiveCompare:rightTitle];
        }];
    }
    NSString *searchText = [self.trackSearchField.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (searchText.length > 0) {
        NSPredicate *searchPredicate = [NSPredicate predicateWithBlock:^BOOL(NSString *fileName, NSDictionary *bindings) {
            return [fileName rangeOfString:searchText options:NSCaseInsensitiveSearch | NSDiacriticInsensitiveSearch].location != NSNotFound;
        }];
        candidateFiles = [candidateFiles filteredArrayUsingPredicate:searchPredicate];
    }
    self.audioFiles = [NSMutableArray arrayWithArray:candidateFiles];

    [self maybeShowEmptyState];
}

#pragma mark - Table view stuff

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    if (self.segmentedControl.selectedSegmentIndex == 0 && section == 0) {
        if (self.selectedPlaylistFilter) {
            return [NSString stringWithFormat:@"Playlist: %@", self.selectedPlaylistFilter];
        }
        return [NSString stringWithFormat:@"%lu TRACKS", (unsigned long)self.audioFiles.count];
    }
    return nil;
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    return nil;
}

- (CGFloat)tableView:(UITableView *)tableView heightForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (self.segmentedControl.selectedSegmentIndex == 0) {
        if (indexPath.section == 1 && self.audioFiles.count == 0) {
            return 0;
        }
    }
    if (self.segmentedControl.selectedSegmentIndex == 0 && indexPath.section == 0) return 88;
    if (self.segmentedControl.selectedSegmentIndex == 1 && indexPath.section == 0) return 78;
    if (self.segmentedControl.selectedSegmentIndex == 1 && indexPath.section == 1) return 84;
    return 72;
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return 2;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    if (self.segmentedControl.selectedSegmentIndex == 0) {
        if (section == 0) return self.audioFiles.count;
        // Nothing downloaded: "Share all" and "Delete all" have nothing to act on.
        if (self.selectedPlaylistFilter == nil && self.audioFiles.count == 0) return 0;
        return (self.selectedPlaylistFilter != nil) ? 1 : 2;
    } else {
        if (section == 0) return 1; // Create Playlist
        return [YTMDownloadMetadata allPlaylists].count;
    }
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"Cell"];
    if (!cell) {
        cell = [[MaxMusicCardCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"Cell"];
    }

    cell.backgroundColor = [UIColor clearColor];
    cell.contentView.backgroundColor = [UIColor clearColor];
    cell.textLabel.textColor = [UIColor whiteColor];
    cell.detailTextLabel.textColor = [[UIColor whiteColor] colorWithAlphaComponent:0.6];
    cell.textLabel.font = [UIFont systemFontOfSize:15 weight:UIFontWeightSemibold];
    cell.detailTextLabel.font = [UIFont systemFontOfSize:12 weight:UIFontWeightRegular];
    cell.imageView.image = nil;
    cell.imageView.backgroundColor = UIColor.clearColor;
    cell.accessoryView = nil;
    cell.accessoryType = UITableViewCellAccessoryNone;
    cell.layoutMargins = UIEdgeInsetsMake(12, 16, 12, 16);
    cell.imageView.contentMode = UIViewContentModeScaleAspectFill;
    cell.imageView.clipsToBounds = YES;
    cell.imageView.layer.cornerRadius = 10;
    cell.backgroundView = [MaxMusicCardCell cardBackgroundViewWithInsets:UIEdgeInsetsMake(6, 0, 6, 0)
                                                             cornerRadius:15.0
                                                            fallbackColor:[UIColor colorWithWhite:1.0 alpha:0.055]
                                                           glassTintColor:nil
                                                              borderColor:[UIColor colorWithWhite:1.0 alpha:0.075]];
    cell.selectedBackgroundView = [MaxMusicCardCell cardBackgroundViewWithInsets:UIEdgeInsetsMake(6, 0, 6, 0)
                                                                    cornerRadius:15.0
                                                                   fallbackColor:[UIColor colorWithRed:1.0 green:0.18 blue:0.27 alpha:0.16]
                                                                  glassTintColor:[UIColor colorWithRed:1.0 green:0.18 blue:0.27 alpha:0.19]
                                                                     borderColor:[UIColor colorWithRed:1.0 green:0.30 blue:0.38 alpha:0.28]];

    if (self.segmentedControl.selectedSegmentIndex == 0) {
        // Tracks view
        if (indexPath.section == 0) {
            NSString *fileName = self.audioFiles[indexPath.row];
            NSString *cleanName = [fileName stringByDeletingPathExtension];
            NSArray *components = [cleanName componentsSeparatedByString:@" - "];

            if (components.count >= 2) {
                cell.textLabel.text = [[components subarrayWithRange:NSMakeRange(1, components.count - 1)] componentsJoinedByString:@" - "];
                cell.detailTextLabel.text = components[0];
            } else {
                cell.textLabel.text = cleanName;
                cell.detailTextLabel.text = LOC(@"MM_OFFLINE_TRACK");
            }

            UIImage *artwork = [[YTMOfflinePlayerManager sharedManager] artworkForAudioName:fileName];
            cell.imageView.image = artwork;
            cell.imageView.contentMode = UIViewContentModeScaleAspectFill;
            cell.imageView.clipsToBounds = YES;
            cell.imageView.layer.cornerRadius = 10;

            YTMOfflinePlayerManager *manager = [YTMOfflinePlayerManager sharedManager];
            BOOL isCurrentPlaying = [manager.currentFileName isEqualToString:fileName] && manager.isPlaying;
            BOOL isSelectedForDeletion = [self.selectedAudioFiles containsObject:fileName];
            cell.selectionStyle = self.isSelectingAudioFiles ? UITableViewCellSelectionStyleDefault : UITableViewCellSelectionStyleDefault;

            if (self.isSelectingAudioFiles) {
                cell.textLabel.textColor = [UIColor whiteColor];
                cell.detailTextLabel.text = components.count >= 2 ? components[0] : LOC(@"MM_OFFLINE_TRACK");
                cell.accessoryView = nil;
                cell.accessoryType = isSelectedForDeletion ? UITableViewCellAccessoryCheckmark : UITableViewCellAccessoryNone;
                cell.tintColor = [UIColor colorWithRed:1.0 green:0.32 blue:0.40 alpha:1.0];
            } else if (isCurrentPlaying) {
                cell.textLabel.textColor = [UIColor colorWithRed:1.0 green:0.36 blue:0.43 alpha:1.0];
                cell.detailTextLabel.text = [NSString stringWithFormat:@"%@ · %@", LOC(@"MM_NOW_PLAYING").localizedUppercaseString, cell.detailTextLabel.text ?: LOC(@"MM_OFFLINE_TRACK")];
                UIImageView *playingBadge = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"speaker.wave.3.fill"]];
                playingBadge.tintColor = [UIColor colorWithRed:1.0 green:0.36 blue:0.43 alpha:1.0];
                playingBadge.frame = CGRectMake(0, 0, 24, 24);
                cell.accessoryView = playingBadge;
                cell.accessoryType = UITableViewCellAccessoryNone;
            } else {
                cell.textLabel.textColor = [UIColor whiteColor];
                cell.accessoryType = UITableViewCellAccessoryNone;
                UIButton *addBtn = [UIButton buttonWithType:UIButtonTypeSystem];
                addBtn.frame = CGRectMake(0, 0, 36, 36);
                [addBtn setImage:[UIImage systemImageNamed:@"plus.circle.fill"] forState:UIControlStateNormal];
                addBtn.tintColor = [UIColor colorWithRed:1.0 green:0.36 blue:0.43 alpha:1.0];
                addBtn.tag = indexPath.row;
                [addBtn addTarget:self action:@selector(didTapAddTrackToPlaylistButton:) forControlEvents:UIControlEventTouchUpInside];
                cell.accessoryView = addBtn;
            }
        }

        if (indexPath.section == 1) {
            cell.imageView.image = nil;
            cell.accessoryView = nil;
            if (self.selectedPlaylistFilter != nil) {
                cell.textLabel.text = LOC(@"MM_SHOW_ALL_DOWNLOADS");
                cell.textLabel.textColor = [UIColor systemBlueColor];
                cell.detailTextLabel.text = nil;
            } else {
                if (indexPath.row == 0) {
                    NSString *shareTitle = LOC(@"SHARE_ALL");
                    if ([shareTitle isEqualToString:@"SHARE_ALL"]) shareTitle = @"Share All Audios";
                    cell.textLabel.text = shareTitle;
                    cell.textLabel.textColor = [UIColor systemBlueColor];
                    cell.detailTextLabel.text = nil;
                } else if (indexPath.row == 1) {
                    NSString *delTitle = LOC(@"DELETE_ALL");
                    if ([delTitle isEqualToString:@"DELETE_ALL"]) delTitle = @"Delete All Downloads";
                    cell.textLabel.text = delTitle;
                    cell.textLabel.textColor = [UIColor colorWithRed:1.0 green:0.36 blue:0.43 alpha:1.0];
                    cell.detailTextLabel.text = nil;
                }
            }
        }
    } else {
        // Playlists view
        cell.accessoryView = nil;
        if (indexPath.section == 0) {
            cell.textLabel.text = LOC(@"MM_CREATE_NEW_PLAYLIST");
            cell.textLabel.textColor = [UIColor colorWithRed:1.0 green:0.42 blue:0.49 alpha:1.0];
            cell.detailTextLabel.text = nil;
            cell.imageView.image = [UIImage systemImageNamed:@"plus.circle.fill"];
            cell.imageView.tintColor = [UIColor colorWithRed:1.0 green:0.32 blue:0.40 alpha:1.0];
        } else {
            NSArray *playlists = [YTMDownloadMetadata allPlaylists];
            if (indexPath.row < playlists.count) {
                NSString *pName = playlists[indexPath.row];
                NSArray *tracks = [YTMDownloadMetadata tracksForPlaylist:pName];
                cell.textLabel.text = pName;
                cell.detailTextLabel.text = [NSString stringWithFormat:@"%lu tracks", (unsigned long)tracks.count];
                NSString *coverFile = tracks.firstObject;
                UIImage *cover = coverFile.length > 0 ? [[YTMOfflinePlayerManager sharedManager] artworkForAudioName:coverFile] : nil;
                cell.imageView.image = cover ?: [UIImage systemImageNamed:@"music.note.list"];
                cell.imageView.tintColor = [UIColor colorWithRed:1.0 green:0.32 blue:0.40 alpha:1.0];
                cell.imageView.backgroundColor = cover ? UIColor.clearColor : [UIColor colorWithRed:1.0 green:0.18 blue:0.27 alpha:0.14];
                cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
            }
        }
    }

    return cell;
}

- (void)didTapAddTrackToPlaylistButton:(UIButton *)sender {
    if (sender.tag < self.audioFiles.count) {
        NSString *fileName = self.audioFiles[sender.tag];
        [self showAddToPlaylistSheetForFile:fileName];
    }
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];

    if (self.segmentedControl.selectedSegmentIndex == 0) {
        if (indexPath.section == 0) {
            if (indexPath.row >= self.audioFiles.count) return;

            NSString *fileName = self.audioFiles[indexPath.row];
            if (self.isSelectingAudioFiles) {
                if ([self.selectedAudioFiles containsObject:fileName]) {
                    [self.selectedAudioFiles removeObject:fileName];
                } else {
                    [self.selectedAudioFiles addObject:fileName];
                }
                [tableView reloadRowsAtIndexPaths:@[indexPath] withRowAnimation:UITableViewRowAnimationNone];
                return;
            }

            YTMOfflinePlayerManager *manager = [YTMOfflinePlayerManager sharedManager];

            // If a song is currently playing, DO NOT change or restart the song! Just open the player!
            if (manager.isPlaying) {
                YTMOfflinePlayerViewController *playerVC = [[YTMOfflinePlayerViewController alloc] init];
                playerVC.modalPresentationStyle = UIModalPresentationFullScreen;
                [self presentViewController:playerVC animated:YES completion:nil];
                return;
            }

            NSString *videoId = [YTMDownloadMetadata videoIdForFileName:fileName] ?: fileName;
            [UIViewController ytm_playVideoWithID:videoId fromSender:[tableView cellForRowAtIndexPath:indexPath]];

            [[YTMOfflinePlayerManager sharedManager] playPlaylist:self.audioFiles startIndex:indexPath.row];
            if (self.miniPlayerView) {
                [self.miniPlayerView updateState];
            }

            YTMOfflinePlayerViewController *playerVC = [[YTMOfflinePlayerViewController alloc] init];
            playerVC.modalPresentationStyle = UIModalPresentationFullScreen;
            [self presentViewController:playerVC animated:YES completion:nil];
        }

        if (indexPath.section == 1) {
            if (self.selectedPlaylistFilter != nil) {
                self.selectedPlaylistFilter = nil;
                [self refreshAudioFiles];
                [self.tableView reloadData];
            } else {
                if (indexPath.row == 0) {
                    [self shareAll:indexPath];
                } else if (indexPath.row == 1) {
                    [self removeAll];
                }
            }
        }
    } else {
        // Playlists section tap
        if (indexPath.section == 0) {
            [self promptCreatePlaylist];
        } else {
            NSArray *playlists = [YTMDownloadMetadata allPlaylists];
            if (indexPath.row < playlists.count) {
                NSString *pName = playlists[indexPath.row];
                [self showPlaylistActionSheetForName:pName];
            }
        }
    }
}

#pragma mark - Context Actions & Swipe

- (UISwipeActionsConfiguration *)tableView:(UITableView *)tableView trailingSwipeActionsConfigurationForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (self.isSelectingAudioFiles || indexPath.section != 0) return nil;

    if (self.segmentedControl.selectedSegmentIndex == 0) {
        NSString *fileName = self.audioFiles[indexPath.row];

        UIContextualAction *deleteAction = [UIContextualAction contextualActionWithStyle:UIContextualActionStyleDestructive title:LOC(@"DELETE") handler:^(UIContextualAction * _Nonnull action, __kindof UIView * _Nonnull sourceView, void (^ _Nonnull completionHandler)(BOOL)) {
            [self showDeleteAlertForFile:fileName indexPath:indexPath];
            completionHandler(YES);
        }];

        UIContextualAction *addPlaylistAction = [UIContextualAction contextualActionWithStyle:UIContextualActionStyleNormal title:LOC(@"MM_PLAYLIST_SHORT") handler:^(UIContextualAction * _Nonnull action, __kindof UIView * _Nonnull sourceView, void (^ _Nonnull completionHandler)(BOOL)) {
            [self showAddToPlaylistSheetForFile:fileName];
            completionHandler(YES);
        }];
        addPlaylistAction.backgroundColor = [UIColor systemBlueColor];

        return [UISwipeActionsConfiguration configurationWithActions:@[deleteAction, addPlaylistAction]];
    } else {
        NSArray *playlists = [YTMDownloadMetadata allPlaylists];
        if (indexPath.row < playlists.count) {
            NSString *pName = playlists[indexPath.row];
            UIContextualAction *deleteP = [UIContextualAction contextualActionWithStyle:UIContextualActionStyleDestructive title:LOC(@"DELETE") handler:^(UIContextualAction * _Nonnull action, __kindof UIView * _Nonnull sourceView, void (^ _Nonnull completionHandler)(BOOL)) {
                [YTMDownloadMetadata deletePlaylistNamed:pName];
                [self.tableView reloadData];
                completionHandler(YES);
            }];
            return [UISwipeActionsConfiguration configurationWithActions:@[deleteP]];
        }
    }

    return nil;
}

#pragma mark - Playlist Management Helpers

- (void)promptCreatePlaylist {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:LOC(@"MM_NEW_PLAYLIST") message:LOC(@"MM_ENTER_PLAYLIST_NAME") preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField * _Nonnull textField) {
        textField.placeholder = LOC(@"MM_PLAYLIST_NAME");
    }];
    
    UIAlertAction *create = [UIAlertAction actionWithTitle:LOC(@"MM_CREATE") style:UIAlertActionStyleDefault handler:^(UIAlertAction * _Nonnull action) {
        UITextField *tf = alert.textFields.firstObject;
        NSString *name = [tf.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (name.length > 0) {
            [YTMDownloadMetadata createPlaylistNamed:name];
            [self.tableView reloadData];
        }
    }];
    
    UIAlertAction *cancel = [UIAlertAction actionWithTitle:LOC(@"CANCEL") style:UIAlertActionStyleCancel handler:nil];
    [alert addAction:cancel];
    [alert addAction:create];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)showAddToPlaylistSheetForFile:(NSString *)fileName {
    NSArray *playlists = [YTMDownloadMetadata allPlaylists];
    
    NSString *cleanTitle = [fileName stringByDeletingPathExtension];
    UIAlertController *sheet = [UIAlertController alertControllerWithTitle:LOC(@"MM_ADD_TO_PLAYLIST") message:cleanTitle preferredStyle:UIAlertControllerStyleActionSheet];
    
    [sheet addAction:[UIAlertAction actionWithTitle:LOC(@"MM_CREATE_NEW_PLAYLIST") style:UIAlertActionStyleDestructive handler:^(UIAlertAction * _Nonnull action) {
        [self promptCreatePlaylist];
    }]];
    
    for (NSString *pName in playlists) {
        [sheet addAction:[UIAlertAction actionWithTitle:pName style:UIAlertActionStyleDefault handler:^(UIAlertAction * _Nonnull action) {
            [YTMDownloadMetadata addTrack:fileName toPlaylist:pName];
            
            UIAlertController *toast = [UIAlertController alertControllerWithTitle:@"Added to Playlist" message:[NSString stringWithFormat:@"'%@' added to %@", cleanTitle, pName] preferredStyle:UIAlertControllerStyleAlert];
            [toast addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
            [self presentViewController:toast animated:YES completion:nil];
        }]];
    }
    
    [sheet addAction:[UIAlertAction actionWithTitle:LOC(@"CANCEL") style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:sheet animated:YES completion:nil];
}

- (void)showPlaylistActionSheetForName:(NSString *)pName {
    NSArray *tracks = [YTMDownloadMetadata tracksForPlaylist:pName];
    
    UIAlertController *sheet = [UIAlertController alertControllerWithTitle:pName message:[NSString stringWithFormat:@"%lu tracks", (unsigned long)tracks.count] preferredStyle:UIAlertControllerStyleActionSheet];
    
    [sheet addAction:[UIAlertAction actionWithTitle:LOC(@"MM_PLAY_PLAYLIST") style:UIAlertActionStyleDefault handler:^(UIAlertAction * _Nonnull action) {
        if (tracks.count > 0) {
            [YTMOfflinePlayerManager sharedManager].isShuffleEnabled = NO;
            [[YTMOfflinePlayerManager sharedManager] playPlaylist:tracks startIndex:0];
            if (self.miniPlayerView) [self.miniPlayerView updateState];
            
            YTMOfflinePlayerViewController *playerVC = [[YTMOfflinePlayerViewController alloc] init];
            playerVC.modalPresentationStyle = UIModalPresentationFullScreen;
            [self presentViewController:playerVC animated:YES completion:nil];
        }
    }]];
    
    [sheet addAction:[UIAlertAction actionWithTitle:LOC(@"MM_SHUFFLE_PLAYLIST") style:UIAlertActionStyleDefault handler:^(UIAlertAction * _Nonnull action) {
        if (tracks.count > 0) {
            [YTMOfflinePlayerManager sharedManager].isShuffleEnabled = YES;
            [[YTMOfflinePlayerManager sharedManager] playPlaylist:tracks startIndex:0];
            if (self.miniPlayerView) [self.miniPlayerView updateState];
            
            YTMOfflinePlayerViewController *playerVC = [[YTMOfflinePlayerViewController alloc] init];
            playerVC.modalPresentationStyle = UIModalPresentationFullScreen;
            [self presentViewController:playerVC animated:YES completion:nil];
        }
    }]];
    
    [sheet addAction:[UIAlertAction actionWithTitle:LOC(@"MM_VIEW_TRACKS") style:UIAlertActionStyleDefault handler:^(UIAlertAction * _Nonnull action) {
        self.selectedPlaylistFilter = pName;
        self.segmentedControl.selectedSegmentIndex = 0;
        [self refreshAudioFiles];
        [self.tableView reloadData];
    }]];
    
    [sheet addAction:[UIAlertAction actionWithTitle:LOC(@"MM_DELETE_PLAYLIST") style:UIAlertActionStyleDestructive handler:^(UIAlertAction * _Nonnull action) {
        [YTMDownloadMetadata deletePlaylistNamed:pName];
        [self.tableView reloadData];
    }]];
    
    [sheet addAction:[UIAlertAction actionWithTitle:LOC(@"CANCEL") style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:sheet animated:YES completion:nil];
}

#pragma mark - Delete & Share Alerts

- (void)showDeleteAlertForFile:(NSString *)fileName indexPath:(NSIndexPath *)indexPath {
    void (^deleteBlock)(void) = ^{
        NSURL *documentsURL = [[[NSFileManager defaultManager] URLsForDirectory:NSDocumentDirectory inDomains:NSUserDomainMask] lastObject];
        NSURL *fileURL = [documentsURL URLByAppendingPathComponent:[NSString stringWithFormat:@"YTMusicUltimate/%@", fileName]];
        NSURL *artworkURL = [documentsURL URLByAppendingPathComponent:[NSString stringWithFormat:@"YTMusicUltimate/%@.png", [fileName stringByDeletingPathExtension]]];

        [[NSFileManager defaultManager] removeItemAtURL:fileURL error:nil];
        [[NSFileManager defaultManager] removeItemAtURL:artworkURL error:nil];

        [YTMDownloadMetadata removeMetadataForFileName:fileName];

        if (indexPath.row < self.audioFiles.count) {
            [self.audioFiles removeObjectAtIndex:indexPath.row];
            if (self.audioFiles.count == 0) {
                // The action rows disappear too, so an animated single-row delete would be inconsistent.
                [self.tableView reloadData];
                [self maybeShowEmptyState];
            } else {
                [self.tableView deleteRowsAtIndexPaths:@[indexPath] withRowAnimation:UITableViewRowAnimationAutomatic];
            }
        } else {
            [self refreshAudioFiles];
            [self.tableView reloadData];
        }
        [self maybeShowEmptyState];
    };

    Class alertClass = NSClassFromString(@"YTAlertView");
    if (alertClass && [alertClass respondsToSelector:@selector(confirmationDialogWithActionHandler:actionTitle:)]) {
        SEL sel = @selector(confirmationDialogWithActionHandler:actionTitle:);
        IMP imp = [alertClass methodForSelector:sel];
        id (*func)(id, SEL, id, id) = (id (*)(id, SEL, id, id))imp;
        YTAlertView *alertView = func(alertClass, sel, deleteBlock, LOC(@"DELETE"));
        alertView.title = @"MaxMusic";
        alertView.subtitle = [NSString stringWithFormat:LOC(@"DELETE_MESSAGE"), [fileName stringByDeletingPathExtension]];
        [alertView show];
    } else {
        UIAlertController *alert = [UIAlertController alertControllerWithTitle:LOC(@"MM_DELETE_FILE") message:[fileName stringByDeletingPathExtension] preferredStyle:UIAlertControllerStyleAlert];
        [alert addAction:[UIAlertAction actionWithTitle:LOC(@"CANCEL") style:UIAlertActionStyleCancel handler:nil]];
        [alert addAction:[UIAlertAction actionWithTitle:LOC(@"DELETE") style:UIAlertActionStyleDestructive handler:^(UIAlertAction * _Nonnull action) {
            deleteBlock();
        }]];
        [self presentViewController:alert animated:YES completion:nil];
    }
}

- (void)shareAll:(NSIndexPath *)indexPath {
    NSURL *documentsURL = [[[NSFileManager defaultManager] URLsForDirectory:NSDocumentDirectory inDomains:NSUserDomainMask] lastObject];
    NSMutableArray *fileURLs = [NSMutableArray array];

    for (NSString *fileName in self.audioFiles) {
        NSURL *fileURL = [documentsURL URLByAppendingPathComponent:[NSString stringWithFormat:@"YTMusicUltimate/%@", fileName]];
        [fileURLs addObject:fileURL];
    }

    UIActivityViewController *activityViewController = [[UIActivityViewController alloc] initWithActivityItems:fileURLs applicationActivities:nil];
    [self presentViewController:activityViewController animated:YES completion:nil];
}

- (void)removeAll {
    void (^removeAllBlock)(void) = ^{
        NSURL *documentsURL = [[[NSFileManager defaultManager] URLsForDirectory:NSDocumentDirectory inDomains:NSUserDomainMask] lastObject];
        NSURL *downloadsURL = [documentsURL URLByAppendingPathComponent:@"YTMusicUltimate"];

        NSError *error;
        NSArray *allFiles = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:downloadsURL.path error:&error];

        for (NSString *fileName in allFiles) {
            NSURL *fileURL = [downloadsURL URLByAppendingPathComponent:fileName];
            [[NSFileManager defaultManager] removeItemAtURL:fileURL error:nil];
            [YTMDownloadMetadata removeMetadataForFileName:fileName];
        }

        [self.audioFiles removeAllObjects];
        [self.tableView reloadData];
        [self maybeShowEmptyState];
    };

    Class alertClass = NSClassFromString(@"YTAlertView");
    if (alertClass && [alertClass respondsToSelector:@selector(confirmationDialogWithActionHandler:actionTitle:)]) {
        SEL sel = @selector(confirmationDialogWithActionHandler:actionTitle:);
        IMP imp = [alertClass methodForSelector:sel];
        id (*func)(id, SEL, id, id) = (id (*)(id, SEL, id, id))imp;
        YTAlertView *alertView = func(alertClass, sel, removeAllBlock, LOC(@"DELETE_ALL"));
        alertView.title = @"MaxMusic";
        alertView.subtitle = LOC(@"DELETE_ALL_MESSAGE");
        [alertView show];
    } else {
        UIAlertController *alert = [UIAlertController alertControllerWithTitle:LOC(@"MM_DELETE_ALL_TITLE") message:LOC(@"DELETE_ALL_MESSAGE") preferredStyle:UIAlertControllerStyleAlert];
        [alert addAction:[UIAlertAction actionWithTitle:LOC(@"CANCEL") style:UIAlertActionStyleCancel handler:nil]];
        [alert addAction:[UIAlertAction actionWithTitle:LOC(@"DELETE_ALL") style:UIAlertActionStyleDestructive handler:^(UIAlertAction * _Nonnull action) {
            removeAllBlock();
        }]];
        [self presentViewController:alert animated:YES completion:nil];
    }
}

@end
