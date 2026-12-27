#import <Foundation/Foundation.h>

// Offline fallback for the normal (online) player.
//
// When the app moves to a song and that song doesn't start (the load fails,
// it hasn't loaded after 3 seconds, or the phone is offline) and the song is
// downloaded, the downloaded copy plays instead, followed by any further
// downloaded songs in the queue. When a local song ends and the connection
// is back, the online queue continues from the next song.
//
// Everything it does is written to YTMusicUltimate/fallback_log.txt.
// On/off: Settings > Player > Offline Fallback (on by default).

// YES while a fallback is playing local copies and holding the online
// player back. YTMOfflinePlayerManager checks this before letting the
// online player take over.
BOOL YTMUOfflineFallbackHoldsOnline(void);

// Ends the fallback because the user picked something to play.
void YTMUOfflineFallbackUserNavigated(NSString *reason);

// For the downloaded-copy bar. During a fallback the two players work in
// tandem on the same song: the downloaded copy plays while the connection
// is out; pressing play on the app's own player hands the song to the
// online player at the same position, and pressing play on the downloaded
// copy hands it back, again at the same position.
BOOL YTMUOfflineFallbackIsActive(void);
// YES when, during a fallback, the online player currently has the music.
BOOL YTMUOfflineFallbackOnlineHasMusic(void);
// The network monitor's view (YES when unknown).
BOOL YTMUOfflineFallbackNetworkIsUp(void);
// The online player's position in the shared song (0 if unknown).
double YTMUOfflineFallbackOnlinePosition(void);
// Play/pause on the downloaded copy (takes the song back if the online
// player has it).
void YTMUOfflineFallbackDownloadedPlayPause(void);
// Adds a line to fallback_log.txt.
void YTMUOfflineFallbackLogLine(NSString *line);

// Set by the play-through playlist downloader while it runs; the fallback
// stays out of the way meanwhile.
extern BOOL gYTMUPlayThroughActive;

