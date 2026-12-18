#import <UIKit/UIKit.h>
#import <Foundation/Foundation.h>
#import <AVKit/AVKit.h>
#import "../Headers/YTAlertView.h"
#import "../Headers/YTMToastController.h"
#import "../Headers/Localization.h"

#import "../Player/YTMOfflineMiniPlayerView.h"

@interface YTMDownloads : UIViewController <UITableViewDelegate, UITableViewDataSource> 
@property (nonatomic, strong) UITableView* tableView;
@property (nonatomic, strong) NSMutableArray *audioFiles;
@property (nonatomic, strong) UIImageView *imageView;
@property (nonatomic, strong) UILabel *label;
@property (nonatomic, strong) YTMOfflineMiniPlayerView *miniPlayerView;
@property (nonatomic, strong) UISegmentedControl *segmentedControl;
@property (nonatomic, strong) UITextField *trackSearchField;
@property (nonatomic, strong) NSString *selectedPlaylistFilter;
@property (nonatomic, strong) UIButton *deleteSelectionButton;
@property (nonatomic, strong) NSMutableSet<NSString *> *selectedAudioFiles;
@property (nonatomic, assign) BOOL isSelectingAudioFiles;
@end
