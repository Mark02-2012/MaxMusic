#import <UIKit/UIKit.h>

// Full RYMD (Return YouTube Music Dislike) settings page, kept as in the RYMD-MaxMusic fork.
// MaxMusic pushes it from the "INTEGRATED TWEAKS" section.
@interface RYMDSettingsController : UIViewController <UITableViewDataSource, UITableViewDelegate, UITextFieldDelegate>
@property (nonatomic, strong) UITableView *tableView;
@end
