//
//  FFXBackgroundKeeper.m
//  3106 — FF External
//

#import "FFXBackgroundKeeper.h"

#import <AVFoundation/AVFoundation.h>

@implementation FFXBackgroundKeeper {
    AVAudioPlayer *_player;
    BOOL _running;
}

+ (instancetype)sharedKeeper
{
    static FFXBackgroundKeeper *shared;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ shared = [FFXBackgroundKeeper new]; });
    return shared;
}

- (BOOL)isRunning { return _running; }

- (BOOL)start
{
    if (_running) return YES;

    NSError *error = nil;
    AVAudioSession *session = AVAudioSession.sharedInstance;

    // MixWithOthers so the game's own audio keeps playing, and
    // DuckOthers is deliberately not used — the game must not quieten.
    if (![session setCategory:AVAudioSessionCategoryPlayback
                  withOptions:AVAudioSessionCategoryOptionMixWithOthers
                        error:&error]) {
        NSLog(@"[FFX] audio session category failed: %@", error);
        return NO;
    }

    if (![session setActive:YES error:&error]) {
        NSLog(@"[FFX] audio session activation failed: %@", error);
        return NO;
    }

    NSData *silence = [self silentWAVData];
    _player = [[AVAudioPlayer alloc] initWithData:silence error:&error];
    if (!_player) {
        NSLog(@"[FFX] silent player init failed: %@", error);
        return NO;
    }

    _player.numberOfLoops = -1;      // loop forever
    _player.volume = 0.0;            // inaudible even at full system volume
    _player.meteringEnabled = NO;

    if (![_player play]) {
        NSLog(@"[FFX] silent playback refused");
        return NO;
    }

    _running = YES;
    return YES;
}

- (void)stop
{
    if (!_running) return;

    [_player stop];
    _player = nil;
    _running = NO;

    [[AVAudioSession sharedInstance] setActive:NO
                                  withOptions:AVAudioSessionSetActiveOptionNotifyOthersOnDeactivation
                                        error:nil];
}

#pragma mark - Silent sample

/// One second of 8 kHz mono 16-bit silence with a RIFF header, built in
/// memory so the app bundle carries no media asset for this.
- (NSData *)silentWAVData
{
    const uint32_t sampleRate = 8000;
    const uint16_t channels = 1;
    const uint16_t bitsPerSample = 16;
    const uint32_t frameCount = sampleRate;             // 1 s
    const uint32_t byteRate = sampleRate * channels * bitsPerSample / 8;
    const uint16_t blockAlign = channels * bitsPerSample / 8;
    const uint32_t dataSize = frameCount * blockAlign;

    NSMutableData *data = [NSMutableData dataWithCapacity:44 + dataSize];

    void (^append)(const void *, NSUInteger) = ^(const void *bytes, NSUInteger length) {
        [data appendBytes:bytes length:length];
    };

    append("RIFF", 4);
    uint32_t chunkSize = 36 + dataSize;
    append(&chunkSize, 4);
    append("WAVE", 4);
    append("fmt ", 4);
    uint32_t fmtSize = 16;
    append(&fmtSize, 4);
    uint16_t audioFormat = 1;                           // PCM
    append(&audioFormat, 2);
    append(&channels, 2);
    append(&sampleRate, 4);
    append(&byteRate, 4);
    append(&blockAlign, 2);
    append(&bitsPerSample, 2);
    append("data", 4);
    append(&dataSize, 4);

    // Zero-filled PCM payload.
    [data increaseLengthBy:dataSize];

    return data;
}

@end
