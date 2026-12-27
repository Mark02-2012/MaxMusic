// Slowed / bass boost / reverb, done on the system audio classes so no private YouTube API is needed.
#import <AVFoundation/AVFoundation.h>
#import <CoreMedia/CoreMedia.h>
#import <objc/runtime.h>
#import <MediaToolbox/MediaToolbox.h>
#import <math.h>
#import "Headers/YTPlayerViewController.h"

static NSDictionary *MMAudioPrefs(void) {
    return [[NSUserDefaults standardUserDefaults] dictionaryForKey:@"YTMUltimate"];
}
static BOOL MMAudioMaster(void) { return [MMAudioPrefs()[@"YTMUltimateIsEnabled"] boolValue]; }
static float MMSpeed(void) {
    float speeds[] = {1.0f, 0.9f, 0.8f, 1.25f};
    NSInteger index = [MMAudioPrefs()[@"audioSpeed"] integerValue];
    return (MMAudioMaster() && index >= 0 && index < 4) ? speeds[index] : 1.0f;
}

#define MM_COMBS 4
#define MM_COMB_MAX 4096
#define MM_AP_MAX 1024
typedef struct {
    float x1, x2, y1, y2;
    float comb[MM_COMBS][MM_COMB_MAX];
    int combPos[MM_COMBS];
    float ap[MM_AP_MAX];
    int apPos;
} MMChannel;
typedef struct { MMChannel channel[2]; } MMState;

static float MMProcess(MMChannel *c, float x, int bass, int reverb, double rate, const double *k) {
    float y = x;
    if (bass > 0) {
        y = (float)(k[0] * x + k[1] * c->x1 + k[2] * c->x2 - k[3] * c->y1 - k[4] * c->y2);
        c->x2 = c->x1; c->x1 = x; c->y2 = c->y1; c->y1 = y;
    }
    if (reverb > 0) {
        static const double times[MM_COMBS] = {0.0297, 0.0371, 0.0411, 0.0437};
        float wet = 0;
        for (int i = 0; i < MM_COMBS; i++) {
            int length = MAX(1, MIN(MM_COMB_MAX, (int)(times[i] * rate)));
            int pos = c->combPos[i] % length;
            float delayed = c->comb[i][pos];
            c->comb[i][pos] = y + delayed * 0.78f;
            c->combPos[i] = pos + 1;
            wet += delayed;
        }
        wet *= 0.25f;
        int length = MAX(1, MIN(MM_AP_MAX, (int)(0.005 * rate)));
        int pos = c->apPos % length;
        float delayed = c->ap[pos];
        float out = delayed - 0.7f * wet;
        c->ap[pos] = wet + 0.7f * out;
        c->apPos = pos + 1;
        y += out * (reverb == 1 ? 0.25f : 0.5f);
    }
    // Soft limiter so boosted bass does not clip harshly.
    if (y > 0.9f) y = 0.9f + 0.1f * tanhf((y - 0.9f) * 10.0f);
    if (y < -0.9f) y = -0.9f + 0.1f * tanhf((y + 0.9f) * 10.0f);
    return y;
}

// RBJ low-shelf at 150 Hz.
static void MMShelf(double rate, int bass, double *k) {
    double A = pow(10.0, (bass >= 2 ? 10.0 : 5.0) / 40.0);
    double w = 2.0 * M_PI * 150.0 / rate, cs = cos(w), alpha = sin(w) / sqrt(2.0), sq = 2.0 * sqrt(A) * alpha;
    double a0 = (A + 1) + (A - 1) * cs + sq;
    k[0] = A * ((A + 1) - (A - 1) * cs + sq) / a0;
    k[1] = 2 * A * ((A - 1) - (A + 1) * cs) / a0;
    k[2] = A * ((A + 1) - (A - 1) * cs - sq) / a0;
    k[3] = -2 * ((A - 1) + (A + 1) * cs) / a0;
    k[4] = ((A + 1) + (A - 1) * cs - sq) / a0;
}

// Returns a processed COPY (or NULL to play the original). YouTube may keep its buffers and feed them
// again after a seek; editing them in place would bake the old effect into the song.
static CMSampleBufferRef MMCreateProcessed(id owner, CMSampleBufferRef buffer) CF_RETURNS_RETAINED {
    NSDictionary *prefs = MMAudioPrefs();
    int bass = (int)[prefs[@"audioBass"] integerValue];
    int reverb = (int)[prefs[@"audioReverb"] integerValue];
    if (![prefs[@"YTMUltimateIsEnabled"] boolValue] || (bass <= 0 && reverb <= 0) || buffer == NULL) return NULL;

    CMFormatDescriptionRef format = CMSampleBufferGetFormatDescription(buffer);
    const AudioStreamBasicDescription *asbd = format ? CMAudioFormatDescriptionGetStreamBasicDescription(format) : NULL;
    // Only decoded PCM can be processed; compressed packets pass through untouched.
    if (asbd == NULL || asbd->mFormatID != kAudioFormatLinearPCM || asbd->mSampleRate <= 0) return NULL;
    BOOL isFloat = (asbd->mFormatFlags & kAudioFormatFlagIsFloat) && asbd->mBitsPerChannel == 32;
    BOOL isShort = !(asbd->mFormatFlags & kAudioFormatFlagIsFloat) && asbd->mBitsPerChannel == 16;
    if (!isFloat && !isShort) return NULL;
    int channels = (int)asbd->mChannelsPerFrame;
    if (channels < 1 || channels > 2) return NULL;

    CMBlockBufferRef block = CMSampleBufferGetDataBuffer(buffer);
    if (block == NULL) return NULL;
    size_t total = CMBlockBufferGetDataLength(block);
    CMBlockBufferRef copy = NULL;
    if (total == 0 || CMBlockBufferCreateWithMemoryBlock(kCFAllocatorDefault, NULL, total, kCFAllocatorDefault, NULL, 0, total,
                                                         kCMBlockBufferAssureMemoryNowFlag, &copy) != kCMBlockBufferNoErr) return NULL;
    char *data = NULL;
    if (CMBlockBufferGetDataPointer(copy, 0, NULL, NULL, &data) != kCMBlockBufferNoErr ||
        CMBlockBufferCopyDataBytes(block, 0, total, data) != kCMBlockBufferNoErr) {
        CFRelease(copy);
        return NULL;
    }

    NSMutableData *storage = objc_getAssociatedObject(owner, @selector(length));
    if (storage == nil) {
        storage = [NSMutableData dataWithLength:sizeof(MMState)];
        objc_setAssociatedObject(owner, @selector(length), storage, OBJC_ASSOCIATION_RETAIN);
    }
    MMState *state = (MMState *)storage.mutableBytes;

    double k[5];
    MMShelf(asbd->mSampleRate, bass, k);

    size_t samples = total / (isFloat ? sizeof(float) : sizeof(int16_t));
    BOOL planar = (asbd->mFormatFlags & kAudioFormatFlagIsNonInterleaved) != 0;
    size_t perChannel = samples / channels;
    for (size_t i = 0; i < samples; i++) {
        int ch = planar ? (int)MIN(channels - 1, (long)(i / MAX((size_t)1, perChannel))) : (int)(i % channels);
        float x = isFloat ? ((float *)data)[i] : ((int16_t *)data)[i] / 32768.0f;
        float y = MMProcess(&state->channel[ch], x, bass, reverb, asbd->mSampleRate, k);
        if (isFloat) ((float *)data)[i] = y;
        else ((int16_t *)data)[i] = (int16_t)(MAX(-1.0f, MIN(1.0f, y)) * 32767.0f);
    }

    CMSampleBufferRef processed = NULL;
    OSStatus status = CMAudioSampleBufferCreateReadyWithPacketDescriptions(kCFAllocatorDefault, copy, format,
        CMSampleBufferGetNumSamples(buffer), CMSampleBufferGetPresentationTimeStamp(buffer), NULL, &processed);
    CFRelease(copy);
    if (status != noErr || processed == NULL) return NULL;
    CMPropagateAttachments(buffer, processed);
    CMSampleBufferSetOutputPresentationTimeStamp(processed, CMSampleBufferGetOutputPresentationTimeStamp(buffer));
    return processed;
}

// ---- downloads and imported files (AVPlayer) ----
static volatile int MMTapBass = 0;
static volatile int MMTapReverb = 0;

static void MMRefreshTapValues(void) {
    NSDictionary *prefs = MMAudioPrefs();
    BOOL enabled = [prefs[@"YTMUltimateIsEnabled"] boolValue];
    MMTapBass = enabled ? (int)[prefs[@"audioBass"] integerValue] : 0;
    MMTapReverb = enabled ? (int)[prefs[@"audioReverb"] integerValue] : 0;
}

typedef struct {
    MMState state;
    double rate;
    BOOL isFloat;
} MMTapContext;

static void MMTapInit(MTAudioProcessingTapRef tap, void *clientInfo, void **storageOut) {
    *storageOut = calloc(1, sizeof(MMTapContext));
}
static void MMTapFinalize(MTAudioProcessingTapRef tap) {
    free(MTAudioProcessingTapGetStorage(tap));
}
static void MMTapPrepare(MTAudioProcessingTapRef tap, CMItemCount maxFrames, const AudioStreamBasicDescription *format) {
    MMTapContext *context = (MMTapContext *)MTAudioProcessingTapGetStorage(tap);
    if (context == NULL) return;
    context->rate = format->mSampleRate;
    context->isFloat = (format->mFormatFlags & kAudioFormatFlagIsFloat) && format->mBitsPerChannel == 32;
}
static void MMTapProcess(MTAudioProcessingTapRef tap, CMItemCount frames, MTAudioProcessingTapFlags flags,
                         AudioBufferList *buffers, CMItemCount *framesOut, MTAudioProcessingTapFlags *flagsOut) {
    if (MTAudioProcessingTapGetSourceAudio(tap, frames, buffers, flagsOut, NULL, framesOut) != noErr) return;
    MMTapContext *context = (MMTapContext *)MTAudioProcessingTapGetStorage(tap);
    int bass = MMTapBass, reverb = MMTapReverb;
    if (context == NULL || !context->isFloat || context->rate <= 0 || (bass <= 0 && reverb <= 0)) return;

    double k[5];
    MMShelf(context->rate, bass, k);
    int channel = 0;
    for (UInt32 b = 0; b < buffers->mNumberBuffers; b++) {
        AudioBuffer *buffer = &buffers->mBuffers[b];
        int count = (int)MAX(1, buffer->mNumberChannels);
        float *samples = (float *)buffer->mData;
        size_t length = buffer->mDataByteSize / sizeof(float) / count;
        for (size_t i = 0; samples != NULL && i < length; i++) {
            for (int c = 0; c < count && channel + c < 2; c++) {
                samples[i * count + c] = MMProcess(&context->state.channel[channel + c], samples[i * count + c],
                                                   bass, reverb, context->rate, k);
            }
        }
        channel += count;
    }
}

// Called by the offline player for every song it loads.
void MaxMusicAttachEffectsTap(AVPlayerItem *item) {
    MMRefreshTapValues();
    AVAssetTrack *track = [item.asset tracksWithMediaType:AVMediaTypeAudio].firstObject;
    if (track == nil) return;

    MTAudioProcessingTapCallbacks callbacks = {0};
    callbacks.version = kMTAudioProcessingTapCallbacksVersion_0;
    callbacks.init = MMTapInit;
    callbacks.finalize = MMTapFinalize;
    callbacks.prepare = MMTapPrepare;
    callbacks.process = MMTapProcess;

    MTAudioProcessingTapRef tap = NULL;
    if (MTAudioProcessingTapCreate(kCFAllocatorDefault, &callbacks, kMTAudioProcessingTapCreationFlag_PostEffects,
                                   &tap) != noErr || tap == NULL) return;
    AVMutableAudioMixInputParameters *parameters =
        [AVMutableAudioMixInputParameters audioMixInputParametersWithTrack:track];
    parameters.audioTapProcessor = tap;
    AVMutableAudioMix *mix = [AVMutableAudioMix audioMix];
    mix.inputParameters = @[parameters];
    item.audioMix = mix;
    CFRelease(tap);
}

// ---- live changes ----
static NSHashTable *MMRateObjects;
static __weak YTPlayerViewController *MMCurrentPlayer;
static float MMLastSpeed = 1.0f;
static NSString *MMLastEffects = nil;

static void MMRemember(id object) {
    @synchronized ([AVPlayer class]) {
        if (MMRateObjects == nil) MMRateObjects = [NSHashTable weakObjectsHashTable];
        [MMRateObjects addObject:object];
    }
}

// The chosen speed is an absolute value (1x = the song's own speed), never a multiplier: these
// setters call each other internally, and multiplying applied the factor twice.
static float MMRate(float requested) {
    float speed = MMSpeed();
    return (requested > 0 && speed != 1.0f) ? speed : requested;
}

static NSString *MMEffectsSignature(void) {
    NSDictionary *prefs = MMAudioPrefs();
    return [NSString stringWithFormat:@"%ld-%ld", (long)[prefs[@"audioBass"] integerValue],
                                      (long)[prefs[@"audioReverb"] integerValue]];
}

static void MMApplyLive(void) {
    MMRefreshTapValues();

    float speed = MMSpeed();
    BOOL speedChanged = speed != MMLastSpeed;
    MMLastSpeed = speed;
    if (speedChanged) {
        NSArray *objects = nil;
        @synchronized ([AVPlayer class]) { objects = MMRateObjects.allObjects; }
        for (id object in objects) {
            // Same selectors on AVPlayer and on the render synchronizer. Paused ones stay paused.
            if ([(AVPlayer *)object rate] > 0) [(AVPlayer *)object setRate:speed];
        }
    }

    // Audio already queued was made with the old settings: seeking to the current position makes the
    // player queue it again, so the change is heard at once.
    NSString *effects = MMEffectsSignature();
    BOOL effectsChanged = ![effects isEqualToString:MMLastEffects];
    MMLastEffects = effects;
    YTPlayerViewController *player = MMCurrentPlayer;
    if ((speedChanged || effectsChanged) && [player respondsToSelector:@selector(seekToTime:)] &&
        [player respondsToSelector:@selector(currentVideoMediaTime)]) {
        [player seekToTime:player.currentVideoMediaTime];
    }
}

%hook YTPlayerViewController
- (void)playbackController:(id)controller didActivateVideo:(id)video withPlaybackData:(id)data {
    %orig;
    MMCurrentPlayer = self;
}
%end

%hook AVSampleBufferAudioRenderer
- (void)enqueueSampleBuffer:(CMSampleBufferRef)sampleBuffer {
    // Varispeed gives the "slowed" sound (pitch follows speed).
    if (MMSpeed() != 1.0f) self.audioTimePitchAlgorithm = AVAudioTimePitchAlgorithmVarispeed;
    CMSampleBufferRef processed = MMCreateProcessed(self, sampleBuffer);
    %orig(processed ? processed : sampleBuffer);
    if (processed) CFRelease(processed);
}
%end

%hook AVSampleBufferRenderSynchronizer
- (void)setRate:(float)rate {
    MMRemember(self);
    %orig(MMRate(rate));
}
- (void)setRate:(float)rate time:(CMTime)time {
    MMRemember(self);
    %orig(MMRate(rate), time);
}
// YouTube must not read the changed speed back and later send it again as its "normal" speed.
- (float)rate {
    float rate = %orig;
    return (rate > 0 && MMSpeed() != 1.0f) ? 1.0f : rate;
}
%end

// Offline player (downloads and imported files).
%hook AVPlayer
- (void)setRate:(float)rate {
    MMRemember(self);
    if (MMSpeed() != 1.0f) self.currentItem.audioTimePitchAlgorithm = AVAudioTimePitchAlgorithmVarispeed;
    %orig(MMRate(rate));
}
- (void)play {
    %orig;
    if (MMSpeed() != 1.0f) [self setRate:1.0f];
}
- (float)rate {
    float rate = %orig;
    return (rate > 0 && MMSpeed() != 1.0f) ? 1.0f : rate;
}
%end

%ctor {
    %init;
    MMLastSpeed = MMSpeed();
    MMLastEffects = MMEffectsSignature();
    MMRefreshTapValues();
    [[NSNotificationCenter defaultCenter] addObserverForName:@"MaxMusicAudioEffectsChanged" object:nil
                                                       queue:[NSOperationQueue mainQueue]
                                                  usingBlock:^(NSNotification *note) { MMApplyLive(); }];
}
