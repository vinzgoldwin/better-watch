#import "MPVKit.h"
#import <QuartzCore/QuartzCore.h>
#import <CoreVideo/CoreVideo.h>
#include "mpv/client.h"
#include "mpv/render_gl.h"
#include <OpenGL/gl3.h>
#include <dlfcn.h>
#include <mach/mach_time.h>
#include <pthread.h>
#include <stdatomic.h>
#include <string.h>

@interface MPVVideoLayer : CAOpenGLLayer
@property(nonatomic, weak) MPVVideoView *video;
@end

@interface MPVVideoView ()
- (BOOL)wantsFrame;
- (BOOL)frameIsDue;
- (void)renderFrame;
- (void)reportSwap;
@property(nonatomic, readonly) CGLContextObj glContext;
@property(nonatomic, readonly) CGLPixelFormatObj glPixelFormat;
@end

@implementation MPVVideoLayer
- (CGLPixelFormatObj)copyCGLPixelFormatForDisplayMask:(uint32_t)mask { return CGLRetainPixelFormat(self.video.glPixelFormat); }
- (CGLContextObj)copyCGLContextForPixelFormat:(CGLPixelFormatObj)pixelFormat { return CGLRetainContext(self.video.glContext); }
- (void)releaseCGLContext:(CGLContextObj)context { CGLReleaseContext(context); }
- (BOOL)canDrawInCGLContext:(CGLContextObj)context pixelFormat:(CGLPixelFormatObj)pixelFormat forLayerTime:(CFTimeInterval)time displayTime:(const CVTimeStamp *)displayTime { return [self.video wantsFrame]; }
- (void)drawInCGLContext:(CGLContextObj)context pixelFormat:(CGLPixelFormatObj)pixelFormat forLayerTime:(CFTimeInterval)time displayTime:(const CVTimeStamp *)displayTime {
    [self.video renderFrame];
    [super drawInCGLContext:context pixelFormat:pixelFormat forLayerTime:time displayTime:displayTime];
    [self.video reportSwap];
}
@end

@implementation MPVVideoView {
    mpv_handle *_mpv;
    mpv_render_context *_renderer;
    pthread_mutex_t _renderLock;
    CVDisplayLinkRef _displayLink;
    dispatch_queue_t _engine;
    dispatch_source_t _timer;
    void (^_snapshot)(NSDictionary *);
    BOOL _closed, _loaded, _seeking;
    NSInteger _seekSequence, _seekReplied;
    NSString *_error;
    atomic_bool _active, _frameQueued, _framePending, _redraw, _eventsQueued;
    _Atomic double _nextDisplay, _refreshPeriod;
}
static void *getGL(void *context, const char *name) { return dlsym(RTLD_DEFAULT, name); }
static void renderUpdate(void *context) {
    MPVVideoView *view = (__bridge MPVVideoView *)context;
    atomic_store(&view->_frameQueued, true);
}
static double hostSeconds(uint64_t time) {
    static double scale;
    if (!scale) { mach_timebase_info_data_t base; mach_timebase_info(&base); scale = (double)base.numer / base.denom / 1e9; }
    return time * scale;
}
static CVReturn displayTick(CVDisplayLinkRef link, const CVTimeStamp *now, const CVTimeStamp *output, CVOptionFlags flags, CVOptionFlags *outFlags, void *context) {
    MPVVideoView *view = (__bridge MPVVideoView *)context;
    atomic_store(&view->_nextDisplay, hostSeconds(output->hostTime));
    if (output->videoTimeScale > 0) atomic_store(&view->_refreshPeriod, (double)output->videoRefreshPeriod / output->videoTimeScale);
    if (!atomic_load(&view->_active) || !(atomic_load(&view->_frameQueued) || atomic_load(&view->_framePending))) return kCVReturnSuccess;
    @autoreleasepool {
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        [view.layer setNeedsDisplay];
        [view.layer displayIfNeeded];
        [CATransaction commit];
        [CATransaction flush];
    }
    return kCVReturnSuccess;
}
static void eventWakeup(void *context) {
    MPVVideoView *view = (__bridge MPVVideoView *)context;
    if (atomic_exchange(&view->_eventsQueued, true)) return;
    dispatch_async(view->_engine, ^{
        atomic_store(&view->_eventsQueued, false);
        [view processEvents];
    });
}
- (instancetype)initWithURL:(NSString *)url start:(double)start volume:(double)volume paused:(BOOL)paused snapshot:(void (^)(NSDictionary *))snapshot {
    self = [super initWithFrame:NSZeroRect];
    if (!self) return nil;
    CGLPixelFormatAttribute attributes[] = {kCGLPFAOpenGLProfile, (CGLPixelFormatAttribute)kCGLOGLPVersion_3_2_Core, kCGLPFADoubleBuffer, kCGLPFAAccelerated, kCGLPFAColorSize, 24, 0};
    GLint formats = 0;
    CGLChoosePixelFormat(attributes, &_glPixelFormat, &formats);
    if (_glPixelFormat) CGLCreateContext(_glPixelFormat, NULL, &_glContext);
    pthread_mutex_init(&_renderLock, NULL);
    atomic_init(&_active, false);
    atomic_init(&_frameQueued, false);
    atomic_init(&_framePending, false);
    atomic_init(&_redraw, false);
    atomic_init(&_nextDisplay, 0);
    atomic_init(&_refreshPeriod, 1.0 / 60);
    atomic_init(&_eventsQueued, false);
    MPVVideoLayer *layer = [MPVVideoLayer layer];
    layer.video = self;
    layer.opaque = YES;
    layer.needsDisplayOnBoundsChange = YES;
    layer.autoresizingMask = kCALayerWidthSizable | kCALayerHeightSizable;
    self.layer = layer;
    self.wantsLayer = YES;
    if (CVDisplayLinkCreateWithActiveCGDisplays(&_displayLink) == kCVReturnSuccess) CVDisplayLinkSetOutputCallback(_displayLink, displayTick, (__bridge void *)self);
    _snapshot = [snapshot copy];
    _engine = dispatch_queue_create("local.better-watch.mpv", DISPATCH_QUEUE_SERIAL);
    dispatch_async(_engine, ^{
        self->_mpv = mpv_create();
        if (!self->_mpv) { [self fail:@"Could not create the playback engine."]; return; }
        NSDictionary *options = @{@"vo":@"libmpv", @"hwdec":@"no", @"config":@"no", @"terminal":@"no", @"input-default-bindings":@"no", @"input-vo-keyboard":@"no", @"osc":@"no", @"osd-level":@"0", @"keep-open":@"yes", @"idle":@"yes", @"cache":@"yes", @"cache-on-disk":@"no", @"demuxer-max-bytes":@"1GiB", @"demuxer-max-back-bytes":@"256MiB", @"demuxer-readahead-secs":@"600", @"cache-secs":@"600", @"cache-pause-initial":@"no", @"cache-pause-wait":@"0.2", @"network-timeout":@"15", @"stream-lavf-o":@"reconnect=1,reconnect_streamed=1,reconnect_on_network_error=1,reconnect_delay_max=2,multiple_requests=1", @"slang":@"en,eng,english", @"sub-auto":@"no", @"audio-display":@"no", @"pause":paused ? @"yes" : @"no", @"volume":[NSString stringWithFormat:@"%f",volume], @"start":[NSString stringWithFormat:@"%f",start]};
        for (NSString *key in options) {
            int result = mpv_set_option_string(self->_mpv, key.UTF8String, [options[key] UTF8String]);
            if (result < 0) { [self fail:[NSString stringWithFormat:@"Playback option %@: %s", key, mpv_error_string(result)]]; return; }
        }
        int result = mpv_initialize(self->_mpv);
        if (result < 0) { [self fail:@(mpv_error_string(result))]; return; }
        [self startObserving];
        const char *loadArgs[] = {"loadfile", url.UTF8String, "replace", NULL};
        int loadResult = mpv_command_async(self->_mpv, 0, loadArgs);
        if (loadResult < 0) { [self fail:@(mpv_error_string(loadResult))]; return; }
        dispatch_async(dispatch_get_main_queue(), ^{
            if (self->_closed) return;
            if (!self->_glContext) { if (self->_snapshot) self->_snapshot(@{@"error":@"Could not create the video surface."}); return; }
            mpv_opengl_init_params gl = {.get_proc_address = getGL};
            mpv_render_param params[] = {{MPV_RENDER_PARAM_API_TYPE, MPV_RENDER_API_TYPE_OPENGL}, {MPV_RENDER_PARAM_OPENGL_INIT_PARAMS, &gl}, {0}};
            CGLLockContext(self->_glContext);
            pthread_mutex_lock(&self->_renderLock);
            CGLSetCurrentContext(self->_glContext);
            mpv_render_context *renderer = NULL;
            int result = mpv_render_context_create(&renderer, self->_mpv, params);
            if (result >= 0) mpv_render_context_set_update_callback(renderer, renderUpdate, (__bridge void *)self);
            CGLSetCurrentContext(NULL);
            self->_renderer = renderer;
            pthread_mutex_unlock(&self->_renderLock);
            CGLUnlockContext(self->_glContext);
            if (result < 0) { if (self->_snapshot) self->_snapshot(@{@"error":@(mpv_error_string(result))}); return; }
            atomic_store(&self->_frameQueued, true);
            [self redraw];
        });
    });
    return self;
}
- (void)fail:(NSString *)message {
    dispatch_async(dispatch_get_main_queue(), ^{ if (!self->_closed && self->_snapshot) self->_snapshot(@{@"error":message}); });
}
static id nodeValue(mpv_node *node) {
    switch (node->format) {
        case MPV_FORMAT_STRING: return node->u.string ? @(node->u.string) : @"";
        case MPV_FORMAT_FLAG: return @(node->u.flag != 0);
        case MPV_FORMAT_INT64: return @(node->u.int64);
        case MPV_FORMAT_DOUBLE: return @(node->u.double_);
        case MPV_FORMAT_NODE_ARRAY: {
            NSMutableArray *array = [NSMutableArray array];
            for (int i=0;i<node->u.list->num;i++) [array addObject:nodeValue(&node->u.list->values[i])];
            return array;
        }
        case MPV_FORMAT_NODE_MAP: {
            NSMutableDictionary *map = [NSMutableDictionary dictionary];
            for (int i=0;i<node->u.list->num;i++) map[@(node->u.list->keys[i])] = nodeValue(&node->u.list->values[i]);
            return map;
        }
        default: return [NSNull null];
    }
}
- (void)startObserving {
    mpv_observe_property(_mpv, 1, "paused-for-cache", MPV_FORMAT_FLAG);
    mpv_observe_property(_mpv, 2, "seeking", MPV_FORMAT_FLAG);
    mpv_set_wakeup_callback(_mpv, eventWakeup, (__bridge void *)self);
    _timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, _engine);
    [self updateSnapshotTimer];
    __weak MPVVideoView *weakSelf = self;
    dispatch_source_set_event_handler(_timer, ^{ [weakSelf publishSnapshot]; });
    dispatch_resume(_timer);
    [self processEvents];
}
- (void)updateReadahead {
    if (!_mpv || !_loaded) return;
    const char *seconds = atomic_load(&_active) ? "600" : "0";
    mpv_set_property_string(_mpv, "demuxer-readahead-secs", seconds);
    mpv_set_property_string(_mpv, "cache-secs", seconds);
}
- (void)updateSnapshotTimer {
    if (!_timer) return;
    dispatch_time_t start = atomic_load(&_active) ? DISPATCH_TIME_NOW : DISPATCH_TIME_FOREVER;
    dispatch_source_set_timer(_timer, start, 250*NSEC_PER_MSEC, 25*NSEC_PER_MSEC);
}
- (void)setActive:(BOOL)active {
    if (_closed || atomic_exchange(&_active, active) == active) return;
    if (active) { [self redraw]; if (_displayLink) CVDisplayLinkStart(_displayLink); }
    else if (_displayLink) CVDisplayLinkStop(_displayLink);
    dispatch_async(_engine, ^{
        [self updateReadahead];
        [self updateSnapshotTimer];
    });
}
- (void)processEvents {
    if (!_mpv) return;
    BOOL changed = NO;
    mpv_event *event;
    while ((event = mpv_wait_event(_mpv, 0))->event_id != MPV_EVENT_NONE) {
        if (event->event_id == MPV_EVENT_FILE_LOADED) { _loaded = YES; [self updateReadahead]; changed = YES; }
        if (event->event_id == MPV_EVENT_END_FILE) {
            mpv_event_end_file *end = event->data;
            if (end->reason == MPV_END_FILE_REASON_ERROR) _error = @(mpv_error_string(end->error));
            _seeking = NO;
            changed = YES;
        }
        if (event->event_id == MPV_EVENT_COMMAND_REPLY) {
            if (event->error < 0) _error = @(mpv_error_string(event->error));
            if (event->reply_userdata > 0) {
                _seekReplied = (NSInteger)event->reply_userdata;
                if (_seekReplied == _seekSequence) {
                    int activeSeek = 0;
                    if (mpv_get_property(_mpv, "seeking", MPV_FORMAT_FLAG, &activeSeek) < 0 || !activeSeek) _seeking = NO;
                }
            }
            changed = YES;
        }
        if (event->event_id == MPV_EVENT_PLAYBACK_RESTART) {
            if (_seekReplied == _seekSequence) _seeking = NO;
            changed = YES;
        }
        if (event->event_id == MPV_EVENT_PROPERTY_CHANGE && atomic_load(&_active)) {
            mpv_event_property *prop = event->data;
            if (prop->name && strcmp(prop->name, "seeking") == 0 && prop->format == MPV_FORMAT_FLAG && prop->data) {
                BOOL activeSeek = (*(int *)prop->data != 0);
                if (activeSeek || _seekReplied == _seekSequence) _seeking = activeSeek;
            }
            changed = YES;
        }
    }
    // Only meaningful events publish while hidden; property reads can themselves wake mpv.
    if (changed) [self publishSnapshot];
}
- (void)publishSnapshot {
    if (!_mpv) return;
    NSMutableDictionary *snapshot = [NSMutableDictionary dictionaryWithObjectsAndKeys:@(_loaded), @"loaded", @(_seeking), @"seeking", @(_seekReplied), @"seek-seq", nil];
    for (NSString *key in @[@"time-pos",@"duration",@"pause",@"paused-for-cache",@"demuxer-cache-duration",@"demuxer-cache-state",@"eof-reached",@"volume",@"mute",@"track-list",@"hwdec-current",@"video-codec",@"video-params",@"frame-drop-count",@"audio-pts"]) {
        mpv_node node;
        if (mpv_get_property(_mpv,key.UTF8String,MPV_FORMAT_NODE,&node) >= 0) {
            snapshot[key] = nodeValue(&node); mpv_free_node_contents(&node);
        }
    }
    if (_error) snapshot[@"error"] = _error;
    dispatch_async(dispatch_get_main_queue(), ^{ if (!self->_closed && self->_snapshot) self->_snapshot(snapshot); });
}
- (BOOL)isCached:(double)target {
    if (!_mpv) return NO;
    double position = 0, cacheEnd = 0;
    if (mpv_get_property(_mpv, "time-pos", MPV_FORMAT_DOUBLE, &position) >= 0 &&
        mpv_get_property(_mpv, "demuxer-cache-time", MPV_FORMAT_DOUBLE, &cacheEnd) >= 0 &&
        target >= position - 0.1 && target <= cacheEnd - 0.5) {
        return YES;
    }
    mpv_node state;
    if (mpv_get_property(_mpv, "demuxer-cache-state", MPV_FORMAT_NODE, &state) < 0) return NO;
    BOOL cached = NO;
    if (state.format == MPV_FORMAT_NODE_MAP) {
        for (int i = 0; i < state.u.list->num; i++) {
            if (strcmp(state.u.list->keys[i], "seekable-ranges") == 0 && state.u.list->values[i].format == MPV_FORMAT_NODE_ARRAY) {
                mpv_node_list *ranges = state.u.list->values[i].u.list;
                for (int j = 0; j < ranges->num; j++) {
                    if (ranges->values[j].format != MPV_FORMAT_NODE_MAP) continue;
                    mpv_node_list *range = ranges->values[j].u.list;
                    double start = -1, end = -1;
                    for (int k = 0; k < range->num; k++) {
                        if (strcmp(range->keys[k], "start") == 0 && range->values[k].format == MPV_FORMAT_DOUBLE) start = range->values[k].u.double_;
                        if (strcmp(range->keys[k], "end") == 0 && range->values[k].format == MPV_FORMAT_DOUBLE) end = range->values[k].u.double_;
                    }
                    if (start >= 0 && end >= start && target >= start && target <= end - 0.5) {
                        cached = YES;
                        break;
                    }
                }
                break;
            }
        }
    }
    mpv_free_node_contents(&state);
    return cached;
}
- (void)seekTo:(double)seconds exact:(BOOL)exact sequence:(NSInteger)sequence {
    if (_closed) return;
    dispatch_async(_engine, ^{
        if (!self->_mpv) return;
        self->_seekSequence = sequence;
        self->_seeking = YES;
        BOOL useExact = exact || [self isCached:seconds];
        NSString *target = [NSString stringWithFormat:@"%f", seconds];
        const char *args[] = {"seek", target.UTF8String, useExact ? "absolute+exact" : "absolute+keyframes", NULL};
        int result = mpv_command_async(self->_mpv, (uint64_t)sequence, args);
        if (result < 0) { self->_seeking = NO; [self fail:@(mpv_error_string(result))]; }
    });
}
- (void)command:(NSArray<NSString *> *)arguments {
    if (_closed) return;
    dispatch_async(_engine, ^{
        if (!self->_mpv) return;
        const char **args = calloc(arguments.count+1,sizeof(char *));
        for (NSUInteger i=0;i<arguments.count;i++) args[i] = arguments[i].UTF8String;
        int result = mpv_command_async(self->_mpv, 0, args);
        free(args);
        if (result < 0) [self fail:@(mpv_error_string(result))];
    });
}
- (void)viewDidMoveToWindow {
    [super viewDidMoveToWindow];
    [NSNotificationCenter.defaultCenter removeObserver:self name:NSWindowDidChangeScreenNotification object:nil];
    if (self.window) [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(followScreen) name:NSWindowDidChangeScreenNotification object:self.window];
    [self followScreen];
}
- (void)followScreen {
    NSNumber *display = self.window.screen.deviceDescription[@"NSScreenNumber"];
    if (_displayLink && display) CVDisplayLinkSetCurrentCGDisplay(_displayLink, display.unsignedIntValue);
}
- (void)viewDidChangeBackingProperties {
    [super viewDidChangeBackingProperties];
    if (self.window) self.layer.contentsScale = self.window.backingScaleFactor;
    [self redraw];
}
- (void)setFrameSize:(NSSize)size { [super setFrameSize:size]; [self redraw]; }
- (void)redraw {
    atomic_store(&_redraw, true);
    [self.layer setNeedsDisplay];
}
- (BOOL)isOpaque { return YES; }
- (BOOL)wantsFrame {
    if (!atomic_load(&_active)) return NO;
    BOOL redraw = atomic_exchange(&_redraw, false), frame = NO;
    pthread_mutex_lock(&_renderLock);
    if (_renderer) {
        if (atomic_exchange(&_frameQueued, false) && (mpv_render_context_update(_renderer) & MPV_RENDER_UPDATE_FRAME)) atomic_store(&_framePending, true);
        frame = atomic_load(&_framePending) && [self frameIsDue];
        if (frame) atomic_store(&_framePending, false);
    }
    pthread_mutex_unlock(&_renderLock);
    return frame || (redraw && _renderer);
}
- (BOOL)frameIsDue {
    mpv_render_frame_info info = {0};
    mpv_render_param param = {MPV_RENDER_PARAM_NEXT_FRAME_INFO, &info};
    if (mpv_render_context_get_info(_renderer, param) < 0 || !(info.flags & MPV_RENDER_FRAME_INFO_PRESENT) || info.target_time <= 0) return YES;
    double lead = (info.target_time - mpv_get_time_ns(_mpv)) / 1e9;
    double untilDisplay = atomic_load(&_nextDisplay) - hostSeconds(mach_absolute_time());
    return lead <= untilDisplay + atomic_load(&_refreshPeriod) / 2;
}
- (void)renderFrame {
    pthread_mutex_lock(&_renderLock);
    if (_renderer) {
        GLint fbo = 0, viewport[4] = {0};
        glGetIntegerv(GL_FRAMEBUFFER_BINDING, &fbo);
        glGetIntegerv(GL_VIEWPORT, viewport);
        mpv_opengl_fbo target = {.fbo=fbo, .w=viewport[2], .h=viewport[3]};
        int flip = 1, block = 0;
        mpv_render_param params[] = {{MPV_RENDER_PARAM_OPENGL_FBO,&target},{MPV_RENDER_PARAM_FLIP_Y,&flip},{MPV_RENDER_PARAM_BLOCK_FOR_TARGET_TIME,&block},{0}};
        if (target.w > 0 && target.h > 0) mpv_render_context_render(_renderer, params);
    }
    pthread_mutex_unlock(&_renderLock);
}
- (void)reportSwap {
    pthread_mutex_lock(&_renderLock);
    if (_renderer) mpv_render_context_report_swap(_renderer);
    pthread_mutex_unlock(&_renderLock);
}
- (void)shutdown {
    if (_closed) return;
    _closed=YES; _snapshot=nil;
    atomic_store(&_active, false);
    if (_displayLink) CVDisplayLinkStop(_displayLink);
    [NSNotificationCenter.defaultCenter removeObserver:self];
    if (_glContext) CGLLockContext(_glContext);
    pthread_mutex_lock(&_renderLock);
    if (_renderer) {
        CGLSetCurrentContext(_glContext);
        mpv_render_context_set_update_callback(_renderer,NULL,NULL);
        mpv_render_context_free(_renderer); _renderer=NULL;
        CGLSetCurrentContext(NULL);
    }
    pthread_mutex_unlock(&_renderLock);
    if (_glContext) CGLUnlockContext(_glContext);
    // Never wait for mpv on the main/render thread, including during teardown.
    dispatch_async(_engine, ^{
        if (self->_timer) { dispatch_source_cancel(self->_timer); self->_timer=nil; }
        if (self->_mpv) {
            mpv_set_wakeup_callback(self->_mpv, NULL, NULL);
            mpv_terminate_destroy(self->_mpv); self->_mpv=NULL;
        }
    });
}
- (void)dealloc {
    if (_displayLink) { CVDisplayLinkStop(_displayLink); CVDisplayLinkRelease(_displayLink); }
    if (_glContext) CGLReleaseContext(_glContext);
    if (_glPixelFormat) CGLReleasePixelFormat(_glPixelFormat);
    pthread_mutex_destroy(&_renderLock);
}
@end
