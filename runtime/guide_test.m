// F10 B1-B4: original 4 failures, fixed 0. At 1080/2160, label size 15/15
// becomes 24.75/50.06. First pad hint, both layouts and local restart each fail once before.
// Real document/layout/shortcut/menu tests; only game, sound and host services are fixtures.
static int replaySaves, replayKeyUsed;
void replay_save_action(int unused) { (void)unused; ++replaySaves; }
int replay_key_in_use(unsigned scan) { (void)scan; return replayKeyUsed; }
// Streaming input adds 10 checks: good 1921/0; repeat/editor-pad/close faults have 6/1/1 failures (1921 checks).
// 4K composition: good 1961/0; old cap 1961/10, unclipped 1961/5, ignored End 1961/10.
// At 2x: 3234x2112 vs 1960x1280 with the old cap; End spill 0 vs 7652 unclipped;
// final line 21367 pixels vs none with End ignored.
// Driven by guide_test.py, including deliberate source mutations. No game or GPU.
// Licences: wrong document 1917/4; omitted row 1917/9; good 1917/0.
// Proof (checks/failures): good 1917/0. Broken production source controls:
// missing 1917/2; empty 1917/1; UTF-8 3357/1; format 2637/10; clamp 1917/10;
// resize/cache 1917/1 each; wrap 837/120; clip 1917/1; priority 1913/88;
// ordering 1917/4; tap 1917/9; release 1917/4; hidden 1917/2; Back 1915/32;
// F10 1917/4; pause 1913/6; opening 1917/4; scale 1917/6; old fonts 2637/6;
// old step 1917/6; modified release 1917/1; wheel 1917/2; page/repeat 1917/4.
// 31 controls rejected; replay key/pad/focus/disconnect: 1917 checks, 8/5/4/2 failures. Large panel 1960x1280; body 10, step 14; 28 lines
// versus 14 in each previous layout, for both Guide and What to test.
#include "guide.m"
#include "stream_key.h"
static int streamEditing, streamActions;
int stream_key_editing(void) { return streamEditing; }
void stream_key_close(void) { streamEditing=0; }
static void stream_action(int unused) { (void)unused; ++streamActions; }
#include "portmenu.m"
#include <stdio.h>
#include <stdlib.h>

uint8_t *G;
int diag_on;
const char *diag_dir="";
Device dev;
CAMetalLayer *layer;
static uint64_t ticks;
static int checks, failures, xbox, opening, pause_on, pause_off, feedback_hold;
static char saved_key[80], saved_value[80];
#define CHECK(x) do { ++checks; if (!(x)) { ++failures; fprintf(stderr,"FAIL %d: %s\n",__LINE__,#x); } } while (0)
uint64_t host_ticks(void) { return ticks; }
void report_request_shot(void) {}
void report_note(const char *fmt,...) { (void)fmt; }
void diag_event(const char *fmt,...) { (void)fmt; }
void user32_menu_opening(void) { ++opening; }
void user32_menu_cursor(void) {}
void feedback_poll_pause(void) {}
void feedback_suppress(unsigned why,int on) { (void)why; feedback_hold=on; }
int user32_pad_layout_xbox(void) { return xbox; }
int user32_pad_battery(void) { return -1; }
static int notices;
static char notice[64];
void overlay_notice(const char *s) { ++notices; snprintf(notice,sizeof notice,"%s",s); }
uint32_t gstr(const char *s) { (void)s; return 0x1234; }
uint32_t call_guest(Cpu *c,uint32_t fn,int n,const uint32_t *args) {
    (void)c; CHECK(fn==0x004B9080u && n==3 && args[1]==1);
    if (args[0]) ++pause_on; else ++pause_off;
    return 0;
}
const char *app_pref(const char *key) { (void)key; return NULL; }
void app_pref_set(const char *key,const char *value) { snprintf(saved_key,sizeof saved_key,"%s",key); snprintf(saved_value,sizeof saved_value,"%s",value); }
int roots_x360_has(const char *feature) { (void)feature; return 1; }
const char *port_build_id(void) { return "test"; }
void osk_note_begin(char *s,size_t n,int p) { (void)s;(void)n;(void)p; }
void osk_note_end(int cancel) { (void)cancel; }
int osk_last_pad(void) { return 0; }
void osk_pass(Cpu *c) { (void)c; }

static void write_text(NSString *path,NSString *text) {
    CHECK([text writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:NULL]);
}
static void layout_tests(NSString *resources) {
    load_document([resources stringByAppendingPathComponent:@"Absent.md"],0);
    CHECK([document.string containsString:@"could not be read"]);
    NSString *path=[resources stringByAppendingPathComponent:@"Fixture.md"];
    write_text(path,@" \n\t"); load_document(path,0); CHECK([document.string containsString:@"empty"]);
    unsigned char invalid[]={0xc3,0x28};
    CHECK([[NSData dataWithBytes:invalid length:2] writeToFile:path atomically:YES]);
    load_document(path,0); CHECK([document.string containsString:@"could not be read"]);
    write_text(path,@"# Heading\n## Smaller\n- A **bold** bullet\n[link](literal) and **unmatched\n");
    load_document(path,0);
    CHECK([document.string containsString:@"Heading"] && ![document.string containsString:@"# Heading"]);
    CHECK([document.string containsString:@"• A bold bullet"]);
    CHECK([document.string containsString:@"[link](literal) and **unmatched"]);
    CTFontRef font=(__bridge CTFontRef)[document attribute:(__bridge NSString *)kCTFontAttributeName atIndex:0 effectiveRange:NULL];
    CHECK(CTFontGetSize(font)==14);   // headings and text are half the panel's old size
    NSRange bold=[document.string rangeOfString:@"bold"];
    font=(__bridge CTFontRef)[document attribute:(__bridge NSString *)kCTFontAttributeName atIndex:bold.location effectiveRange:NULL];
    CHECK((CTFontGetSymbolicTraits(font)&kCTFontBoldTrait)!=0);
    CHECK(CTFontGetSize(font)==10);
    NSRange smaller=[document.string rangeOfString:@"Smaller"];
    font=(__bridge CTFontRef)[document attribute:(__bridge NSString *)kCTFontAttributeName atIndex:smaller.location effectiveRange:NULL];
    CHECK(CTFontGetSize(font)==12);
    NSMutableString *density=[NSMutableString string];
    for(int i=0;i<100;++i)[density appendString:@"A short line\n"];
    for(int testing=0;testing<2;++testing) {
        write_text(path,density);load_document(path,testing);layout(916,398);
        unsigned visible=0;
        for(NSNumber *y in baselines)visible+=y.doubleValue<=398;
        CHECK(visible==28);
        CHECK(baselines[1].doubleValue-baselines[0].doubleValue==14);
        CHECK(visible>398/28); // both previous layouts: 14 visible lines
        CHECK(PW==980 && PH==640 && guide_scale_cap()==2);
        CHECK(fit_scale(CGSizeMake(3840,2160))*PW==1960);
        printf("guide density: %s panel=1960x1280 font=10 step=14 visible=%u previous=14/14\n",testing?"Testing":"Guide",visible);
    }
    NSMutableString *longtext=[NSMutableString stringWithString:@"# Long guide\n"];
    for (int i=0;i<120;++i) [longtext appendFormat:@"Paragraph %d: café 日本語 🚗 %@\n",i,[@"unbrokené🚗" stringByPaddingToLength:220 withString:@"é" startingAtIndex:0]];
    [longtext appendString:@"FINAL-LINE"];
    write_text(path,longtext); load_document(path,0); layout(500,398);
    CHECK(lines.count>120 && content_height>398);
    CHECK(baselines.count==lines.count);
    id cached=lines; layout(500,398); CHECK(cached==lines);
    double last=-1;
    for (NSNumber *y in baselines) { CHECK(y.doubleValue>last); last=y.doubleValue; }
    for (id item in lines) {
        CTLineRef line=(__bridge CTLineRef)item;
        CHECK(CTLineGetTypographicBounds(line,NULL,NULL,NULL)<=500.01);
        CFRange range=CTLineGetStringRange(line);
        NSString *piece=[document.string substringWithRange:NSMakeRange(range.location,range.length)];
        CHECK([piece dataUsingEncoding:NSUTF8StringEncoding]!=nil);
    }
    for (int i=0;i<500;++i) guide_scroll(100);
    CHECK(offset==content_height-viewport_height);
    CFRange final=CTLineGetStringRange((__bridge CTLineRef)lines.lastObject);
    CHECK((NSUInteger)(final.location+final.length)==document.length);
    CHECK(baselines.lastObject.doubleValue-offset<=viewport_height);
    guide_command(GUIDE_HOME); CHECK(offset==0);
    guide_command(GUIDE_DOWN); CHECK(offset==14);
    guide_command(GUIDE_UP); CHECK(offset==0);
    guide_command(GUIDE_PAGE_DOWN); CHECK(offset==384);
    guide_command(GUIDE_PAGE_UP); CHECK(offset==0);
    guide_command(GUIDE_END); CHECK(offset==content_height-398);
    // Draw the actual clipped text and scrollbar into a bitmap; all guide pixels stay in their viewport.
    CGColorSpaceRef space=CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef ctx=CGBitmapContextCreate(NULL,980,640,8,980*4,space,(CGBitmapInfo)kCGImageAlphaPremultipliedLast);
    CGColorSpaceRelease(space); CHECK(ctx!=NULL);
    guide_draw(ctx,640,CGRectMake(32,116,916,398),0);
    guide_command(GUIDE_END); guide_draw(ctx,640,CGRectMake(32,116,916,398),1);
    unsigned char *pixels=CGBitmapContextGetData(ctx);
    unsigned ink=0, spill=0;
    // Bitmap rows run from the image top; the document occupies rows 116 through 513.
    for (int y=116;y<514;++y) for (int x=0;x<980;++x) {
        if (pixels[(y*980+x)*4+3]) { if (x>=32 && x<948) ++ink; else ++spill; }
    }
    for (int y=90;y<538;++y) if (y<116 || y>=514)
        for (int x=32;x<928;++x) spill+=pixels[(y*980+x)*4+3]!=0;
    if (spill || ink<=100) {
        fprintf(stderr,"bitmap ink=%u spill=%u row spans:",ink,spill);
        int in=0;
        for (int y=0;y<=640;++y) {
            int hit=0;
            if (y<640) for (int x=32;x<928;++x) if (pixels[(y*980+x)*4+3]) { hit=1; break; }
            if (hit && !in) fprintf(stderr," %d-",y);
            if (!hit && in) fprintf(stderr,"%d",y-1);
            in=hit;
        }
        fprintf(stderr,"\n");
    }
    CHECK(ink>100 && spill==0);
    CGContextRelease(ctx);
    layout(20000,1000000); CHECK(offset==0); // resize must re-clamp an old end position
    layout(1,398); CHECK(lines.count>120); // never stall on an oversized UTF-8 cluster
    for (int i=0;i<500;++i) guide_scroll(-100);
    CHECK(offset==0);
    guide_command(GUIDE_BACK); CHECK(!guide_active());
}
static GuideShortcutResult shortcut(GuideShortcut *s,double t,uint32_t p,int choice,int enabled,int open) {
    return guide_shortcut(s,t,p,0,0,1,choice,enabled,open);
}
static void shortcut_tests(void) {
    for (int choice=0;choice<4;++choice) {
        GuideShortcut s={0}; GuideShortcutResult r;
        r=shortcut(&s,1,CREATE,choice,1,0); CHECK(r.hide&CREATE); CHECK(!r.action);
        r=shortcut(&s,1.2,CREATE|R3,choice,1,0); CHECK((r.hide&(CREATE|R3))==(CREATE|R3)); CHECK(!r.action);
        r=shortcut(&s,1.54,CREATE|R3,choice,1,0); CHECK(!r.action);
        r=shortcut(&s,1.56,CREATE|R3,choice,1,0); CHECK(r.action==2 && !r.inject);
        r=shortcut(&s,2,CREATE|R3,choice,1,1); CHECK(!r.action);
        r=shortcut(&s,2.1,CREATE|R3,choice,1,0); CHECK(!r.action && (r.hide&(CREATE|R3))==(CREATE|R3));
        r=shortcut(&s,2.2,R3,choice,1,0); CHECK(r.hide&R3); CHECK(!r.inject);
        r=shortcut(&s,2.3,0,choice,1,0); CHECK(!r.hide && !r.inject);
        s=(GuideShortcut){0};
        shortcut(&s,1,CREATE,choice,1,0); r=shortcut(&s,1.1,0,choice,1,0);
        CHECK(r.inject==CREATE); r=shortcut(&s,1.15,0,choice,1,0); CHECK(r.inject==CREATE);
        r=shortcut(&s,1.3,0,choice,1,0); CHECK(!r.inject);
        s=(GuideShortcut){0};
        shortcut(&s,1,R3,choice,1,0); shortcut(&s,1.1,R3|CREATE,choice,1,0);
        r=shortcut(&s,1.8,R3|CREATE,choice,1,0); CHECK(r.action!=2);
        s=(GuideShortcut){0};
        shortcut(&s,1,R3|CREATE,choice,1,0); r=shortcut(&s,1.8,R3|CREATE,choice,1,0); CHECK(r.action!=2);
        s=(GuideShortcut){0};
        shortcut(&s,1,CREATE,choice,0,0); shortcut(&s,1.1,CREATE|R3,choice,0,0);
        r=shortcut(&s,1.8,CREATE|R3,choice,0,0); CHECK(r.action!=2);
    }
    GuideShortcut s={0}; GuideShortcutResult r;
    r=guide_shortcut(&s,1,0,0,1,1,0,1,0); CHECK(r.action==1);
    s=(GuideShortcut){0}; r=guide_shortcut(&s,1,0,1,0,1,1,1,0); CHECK(r.action==1);
    s=(GuideShortcut){0}; shortcut(&s,1,L3|R3,2,1,0); r=shortcut(&s,1.41,L3|R3,2,1,0); CHECK(r.action==1);
    s=(GuideShortcut){0}; shortcut(&s,1,CREATE,3,1,0); r=shortcut(&s,1.51,CREATE,3,1,0); CHECK(r.action==1);
    s=(GuideShortcut){0}; guide_shortcut(&s,1,CREATE,0,0,0,0,1,0);
    r=guide_shortcut(&s,1.51,CREATE,0,0,0,0,1,0); CHECK(r.action==1); // Xbox default fallback
    s=(GuideShortcut){0}; shortcut(&s,1,0,1,1,0); r=shortcut(&s,1.2,R3,1,1,0); CHECK(!r.hide && !r.action);
    s=(GuideShortcut){0}; shortcut(&s,1,CREATE,1,1,0); shortcut(&s,1.1,CREATE|R3,1,1,0);
    r=shortcut(&s,1.2,R3,1,1,0); CHECK((r.hide&R3)!=0 && r.inject==CREATE && !r.action);
    r=shortcut(&s,1.4,0,1,1,0); CHECK(!r.hide && !r.inject);
    s=(GuideShortcut){0}; r=shortcut(&s,1,CREATE,1,0,0); CHECK(!r.hide && !r.inject); // Off preserves the raw tap
}
static uint32_t pad(uint32_t buttons,int down) {
    uint32_t inject; ticks+=100000000;
    return portmenu_pad(buttons,0,down,0,0,0,0,0,0,1,&inject);
}
static void f10_input_tests(Setting *button) {
    M32(GAMEFLOW_STATE)=3;
    button->value=2;
    device=0;
    pad(0,0); pad(0,0);
    int once=notices==1 && !strcmp(saved_key,"controls.menu_hint_seen") && strstr(notice,"L3") && strstr(notice,"R3") && strstr(notice,"settings");
    pad(B_L3|B_R3,0); ticks+=500000000; pad(B_L3|B_R3,0);
    char hints[256]; help_line(hints,sizeof hints);
    CHECK(once && is_open && device==2 && strstr(hints,"D-pad") && notices==1); // B2
    pad(0,0);
    int mapped=0;
    for (xbox=0;xbox<=1;++xbox) {
        button->value=2;
        set_open(1); set_tab(SET_CONTROLS);
        status[0]=0;
        pad(xbox ? B_TRIANGLE : B_CIRCLE,0); pad(0,0);
        int reset=is_open && button->value==0 && !strcmp(status,"Reset to Touch");
        pad(xbox ? B_CIRCLE : B_TRIANGLE,0); pad(0,0);
        mapped+=reset && !is_open;
        set_open(0);
    }
    CHECK(mapped==2); // B3
    xbox=0; button->value=0; status_until=0;
    static Setting restart={.id="diag.restart_game",.category=SET_DISPLAY,.type=SET_ACTION,.label="Restart game"};
    static Setting option={.id="fixture.option",.category=SET_PICTURE,.type=SET_TOGGLE,.label="World lighting",.restart=1};
    settings_add(&restart); settings_add(&option);
    Setting *list[128];
    set_open(1); set_tab(SET_PICTURE);
    change(current(),1);
    int local=current()==&option && rows(tab,list,128)==2 && list[1]==&restart &&
              rows(SET_DISPLAY,list,128)==1 && list[0]==&restart;
    change(&option,-1);
    CHECK(local && rows(tab,list,128)==1 && current()==&option); // B4
    set_open(0);
}
static void menu_tests(NSString *resources) {
    static const char *const choices[]={"Touch", "Home", "Sticks", "View"};
    static Setting menubtn={.id="controls.menu_button",.category=SET_CONTROLS,.type=SET_CHOICE,.choices=choices,.nchoices=4};
    settings_add(&menubtn); settings_init();
    f10_input_tests(&menubtn);
    CHECK(!strcmp(settings_category_names[SET_DIAGNOSTICS],"Help"));
    Setting *rs[128];
    guide_refresh(); int n=rows(SET_DIAGNOSTICS,rs,128);
    CHECK(n==2 && rs[0]==&guide_row && rs[1]==&licences_row);
    write_text([resources stringByAppendingPathComponent:@"Testing.md"],@"# Test checklist\nFirst\nLast\n");
    n=rows(SET_DIAGNOSTICS,rs,128); CHECK(n==3 && rs[0]==&guide_row && rs[1]==&testing_row && rs[2]==&licences_row);
    // The direct shortcut is a hidden switch, Off by default; the chord checks below turn it on.
    CHECK(shortcut_row.def==1 && shortcut_row.hidden);
    CHECK(settings_set(&shortcut_row,0)); CHECK(!strcmp(saved_key,"controls.guide_button")); CHECK(!strcmp(saved_value,"view_r3"));
    for (int flow=3;flow<=6;flow+=3) for (xbox=0;xbox<=1;++xbox) {
        M32(GAMEFLOW_STATE)=flow; M32(SND_CTL_STATES)=0;
        set_open(0); guide_close(); pad(0,0);
        pad(CREATE,0); pad(CREATE|R3,0); ticks+=400000000;
        int oldsel=sel;
        CHECK(pad(CREATE|R3,1)==~0u); CHECK(portmenu_is_open() && guide_active());
        CHECK(tab==SET_DIAGNOSTICS && sel==0); (void)oldsel;
        CHECK(![title isEqualToString:@"What to test"]); // chord always opens Guide
        CHECK(portmenu_hold()==(flow==6) && feedback_hold==1);
        Cpu c={0}; int before=pause_on; portmenu_pass(&c); CHECK(pause_on==before+(flow==6));
        layout(500,398); pad(CREATE|R3,1); CHECK(offset==14); pad(0,0);
        pad(0,1); CHECK(offset>0); pad(0,0);
        portmenu_key(0x24,1,0); CHECK(offset==0);
        portmenu_key(0x22,1,0); CHECK(offset==384);
        portmenu_key(0x21,1,0); CHECK(offset==0);
        pad(B_R1,0); CHECK(offset==384); pad(0,0);
        pad(B_L1,0); CHECK(offset==0); pad(0,0);
        // The same left-stick thresholds and repeat cadence serve both layouts.
        uint32_t injected;
        ticks+=100000000; portmenu_pad(0,0,0,0,0,0,-0.8f,0,0,1,&injected); CHECK(offset==14);
        ticks+=100000000; portmenu_pad(0,0,0,0,0,0,-0.8f,0,0,1,&injected); CHECK(offset==14);
        ticks+=310000000; portmenu_pad(0,0,0,0,0,0,-0.8f,0,0,1,&injected); CHECK(offset==28);
        pad(0,0);
        portmenu_key(0x23,1,0); CHECK(offset==content_height-viewport_height);
        portmenu_key(0x1B,1,0); CHECK(!guide_active() && portmenu_is_open());
        CHECK(portmenu_hold()==(flow==6));
        uint32_t back=xbox ? B_CIRCLE : B_TRIANGLE;
        pad(back,0); CHECK(!portmenu_is_open()); CHECK((pad(back,0)&back)!=0); pad(0,0);
        portmenu_pass(&c); CHECK(!feedback_hold);
        portmenu_key(0x79,1,0); CHECK(portmenu_is_open());
        set_tab(SET_DIAGNOSTICS); sel=1; portmenu_key(0x0D,1,0); CHECK(guide_active() && [title isEqualToString:@"What to test"]);
        layout(500,28); portmenu_key(0x23,1,0); CHECK(offset>0);
        pad(0,0); pad(back,0); CHECK(portmenu_is_open() && !guide_active()); pad(0,0);
        sel=1; portmenu_key(0x0D,1,0); portmenu_key(0x79,1,0);
        CHECK(!portmenu_is_open() && !guide_active());
    }
    set_open(1); set_tab(SET_DIAGNOSTICS); guide_refresh();
    Setting *licences = settings_find("help.licences"); CHECK(licences && licences->apply);
    if (licences && licences->apply) licences->apply(0);
    CHECK(guide_active() && [title isEqualToString:@"Licences"]);
    CHECK([document.string containsString:@"compiled static libraries"]);
    CHECK([document.string containsString:@"END OF TERMS AND CONDITIONS"]);
    CHECK([document.string containsString:@"Independent JPEG Group"]);
    CHECK([document.string containsString:@"media/PREBUILT.md"]);
    guide_close(); set_open(0);
    CHECK(opening>=8 && pause_on==pause_off);
    // An already paused game retains its own sound state.
    M32(GAMEFLOW_STATE)=6; M32(SND_CTL_STATES)=2; set_open(1);
    Cpu c={0}; int before=pause_on; portmenu_pass(&c); CHECK(pause_on==before);
    set_open(0); portmenu_pass(&c); CHECK(pause_on==before);
    guide_open(0); CHECK(guide_scale_cap()==2);
    CHECK(fit_scale(CGSizeMake(3840,2160))==2);
    CHECK(fit_scale(CGSizeMake(1280,720))<=1.1);
    guide_close();
    // Real mouse dispatch uses the guide's larger panel geometry, including its Back control.
    layer=(CAMetalLayer *)[CALayer layer]; layer.bounds=CGRectMake(0,0,1280,720);
    set_open(1); set_tab(SET_DIAGNOSTICS); guide_open(0); layout(916,398);
    CHECK(portmenu_mouse(4,640,360,-3)==1 && offset==42);
    CHECK(portmenu_mouse(4,640,360,1000)==1 && offset==0);
    double f=fit_scale(layer.bounds.size), ox,oy; panel_origin(layer.bounds.size,f,&ox,&oy);
    CHECK(portmenu_mouse(1,ox+900*f,oy+65*f,0)==1 && !guide_active() && portmenu_is_open());
    set_open(0); layer=nil;
    [NSFileManager.defaultManager removeItemAtPath:[resources stringByAppendingPathComponent:@"Testing.md"] error:NULL];
    n=rows(SET_DIAGNOSTICS,rs,128); CHECK(n==2 && rs[0]==&guide_row && rs[1]==&licences_row);
}
// Supply window metrics without creating a window or a Metal device.
@interface GuideRasterView : NSObject <CALayerDelegate>
@property CGFloat backingScaleFactor;
@end
@implementation GuideRasterView
- (BOOL)isKindOfClass:(Class)cls { return cls==NSView.class || [super isKindOfClass:cls]; }
- (NSWindow *)window { return (NSWindow *)self; }
@end

enum { RASTER_W=3840, RASTER_H=2160 };

static CGContextRef guide_composite(double backing) {
    int rendered=render();
    CHECK(rendered);
    if (!rendered) return NULL;
    CGContextRef ctx=bitmap(RASTER_W,RASTER_H,backing,backing);
    if (ctx) [layer renderInContext:ctx];
    CHECK(ctx!=NULL);
    return ctx;
}

static CGRect guide_panel_pixels(CGContextRef image) {
    const uint32_t *pixels=CGBitmapContextGetData(image);
    int left=RASTER_W, top=RASTER_H, right=-1, bottom=-1;
    for (int y=0;y<RASTER_H;++y) for (int x=0;x<RASTER_W;++x) {
        if ((pixels[y*RASTER_W+x]>>24)<=128) continue; // above the dim layer's 45% opacity
        if (x<left) left=x;
        if (x>right) right=x;
        if (y<top) top=y;
        if (y>bottom) bottom=y;
    }
    if (right<0) return CGRectNull;
    return CGRectMake(left,top,right-left+1,bottom-top+1);
}

// Keep the cached layout, baselines and scroll state while omitting selected glyphs.
static CGContextRef guide_without_ink(double backing, NSRange omitted) {
    NSMutableArray *saved=lines;
    lines=[saved mutableCopy];
    NSAttributedString *empty=[[NSAttributedString alloc] initWithString:@""];
    id blank=CFBridgingRelease(CTLineCreateWithAttributedString((__bridge CFAttributedStringRef)empty));
    for (NSUInteger i=omitted.location;i<NSMaxRange(omitted);++i) lines[i]=blank;
    CGContextRef image=guide_composite(backing);
    lines=saved;
    return image;
}

static unsigned guide_ink(CGContextRef image, CGContextRef reference, CGRect viewport, unsigned *spill) {
    const uint32_t *actual=CGBitmapContextGetData(image), *blank=CGBitmapContextGetData(reference);
    double left=CGRectGetMinX(viewport), right=CGRectGetMaxX(viewport);
    double top=CGRectGetMinY(viewport), bottom=CGRectGetMaxY(viewport);
    unsigned ink=0;
    *spill=0;
    for (int y=0;y<RASTER_H;++y) for (int x=0;x<RASTER_W;++x) {
        int i=y*RASTER_W+x;
        if (actual[i]==blank[i]) continue;
        if (x>=left && x<right && y>=top && y<bottom) ++ink;
        else ++*spill;
    }
    return ink;
}

static void guide_raster_page(double backing, CGRect expected, int at_end) {
    CGContextRef image=guide_composite(backing);
    if (!image) return;
    if (!at_end) {
        CGRect bounds=guide_panel_pixels(image);
        CGImageRef contents=(__bridge CGImageRef)panel_layer.contents;
        CHECK(contents && panel_layer.contentsScale==backing &&
              CGImageGetWidth(contents)==expected.size.width && CGImageGetHeight(contents)==expected.size.height);
        int bounds_match=CGRectEqualToRect(bounds,expected);
        CHECK(bounds_match);
        printf("guide 4K %.0fx panel=%.0fx%.0f at %.0f,%.0f expected bounds %s\n",
               backing,bounds.size.width,bounds.size.height,bounds.origin.x,bounds.origin.y,
               bounds_match?"matched":"mismatch");
    }
    // The viewport is specified in top-left panel points. Include pixels intersected by a fractional edge.
    CGRect frame=panel_layer.frame;
    double k=frame.size.height*backing/640;
    CGRect viewport=CGRectIntegral(CGRectMake(frame.origin.x*backing+32*k,
        RASTER_H-CGRectGetMaxY(frame)*backing+116*k,916*k,406*k));
    CGContextRef blank=guide_without_ink(backing,NSMakeRange(0,lines.count));
    if (blank) {
        unsigned spill;
        unsigned ink=guide_ink(image,blank,viewport,&spill);
        printf("guide 4K %.0fx %s ink=%u spill=%u\n",backing,at_end?"End":"Home",ink,spill);
        CHECK(ink>0 && spill==0);
        CGContextRelease(blank);
    }
    if (at_end) {
        NSUInteger end=[document.string stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].length;
        unsigned ink=0, spill=0;
        for (NSUInteger i=lines.count;i>0;--i) {
            CFRange range=CTLineGetStringRange((__bridge CTLineRef)lines[i-1]);
            if (range.location<0 || (NSUInteger)range.location>=end) continue;
            blank=guide_without_ink(backing,NSMakeRange(i-1,1));
            if (blank) {
                ink=guide_ink(image,blank,viewport,&spill);
                CGContextRelease(blank);
            }
            break;
        }
        printf("guide 4K %.0fx last line ink=%u spill=%u\n",backing,ink,spill);
        CHECK(ink>0 && spill==0);
    }
    CGContextRelease(image);
}

static void guide_raster_tests(void) {
    __attribute__((objc_precise_lifetime)) GuideRasterView *view=[GuideRasterView new];
    layer=(CAMetalLayer *)[CALayer layer]; // software composition of the production panel and dim sublayers
    layer.delegate=view;
    set_open(1);
    layers(1);
    set_tab(SET_DIAGNOSTICS);
    int fits=0;
    for (int h=1080;h<=2160;h*=2) {
        view.backingScaleFactor=1;
        layer.bounds=CGRectMake(0,0,h*16/9,h);
        CHECK(render());
        CGRect frame=panel_layer.frame;
        double scale=frame.size.height/PH;
        fits+=CGRectContainsRect(layer.bounds,frame) && 15*scale>=0.02*h &&
              LIST_Y+visible_rows()*ROW<=PH-108;
        printf("F10 %d row %.2f label %.2f\n",h,ROW*scale,15*scale);
        const char *prefix=getenv("F10_SHOTS");
        if (prefix) {
            CGContextRef shot=bitmap(h*16/9,h,1,1);
            [layer renderInContext:shot];
            CGImageRef img=CGBitmapContextCreateImage(shot);
            NSBitmapImageRep *rep=[[NSBitmapImageRep alloc] initWithCGImage:img];
            NSData *jpg=[rep representationUsingType:NSBitmapImageFileTypeJPEG properties:@{NSImageCompressionFactor:@0.85}];
            CHECK(([jpg writeToFile:[NSString stringWithFormat:@"%s-%d.jpg",prefix,h] atomically:YES]));
            CGImageRelease(img); CGContextRelease(shot);
        }
    }
    CHECK(fits==2); // B1
    for (int backing=1;backing<=2;++backing) {
        @autoreleasepool {
            view.backingScaleFactor=backing;
            layer.bounds=CGRectMake(0,0,RASTER_W/backing,RASTER_H/backing);
            guide_row.apply(0);
            CGRect expected=backing==1 ? CGRectMake(940,440,1960,1280) : CGRectMake(303,24,3234,2112);
            guide_raster_page(backing,expected,0);
            CHECK(portmenu_key(0x23,1,0)==1); // End through production dispatch
            CHECK(portmenu_key(0x23,0,0)==1);
            guide_raster_page(backing,expected,1);
        }
    }
    set_open(0);
    layers(0);
    layer.delegate=nil;
    layer=nil;
}

static void replay_menu_tests(void) {
    static const char *const keys[]={"F8","F7","F6"}, *const pads[]={"Off","L3","R3"};
    static Setting keyEnabled={.id="controls.replay_key_enabled",.type=SET_TOGGLE,.pref="",.def=1};
    static Setting key={.id="controls.replay_key",.type=SET_CHOICE,.choices=keys,.nchoices=3,.pref=""};
    static Setting chord={.id="controls.replay_pad",.type=SET_CHOICE,.choices=pads,.nchoices=3,.pref="",.def=1};
    settings_add(&keyEnabled); settings_add(&key); settings_add(&chord);
    set_open(0); guide_close(); pad(0,0);
    for(int i=0;i<100;++i) CHECK(portmenu_key(0x77,1,i!=0)==1);
    CHECK(replaySaves==1); CHECK(portmenu_key(0x77,0,0)==1);
    replayKeyUsed=1;
    CHECK(portmenu_key(0x77,1,0)==0 && replaySaves==1);
    replayKeyUsed=0;
    CHECK(portmenu_key(0x77,0,0)==0);
    set_open(1); portmenu_key(0x77,1,0); CHECK(replaySaves==1);
    set_open(0); CHECK(portmenu_key(0x77,0,0)==1);
    const uint32_t combo=B_L1|B_R1|B_L3;
    for(int i=0;i<100;++i) CHECK((pad(combo,0)&combo)==combo);
    CHECK(replaySaves==2); pad(0,0);
    pad(B_L1,0); replay_controls_cancel(); pad(combo,0);
    CHECK(replaySaves==2); pad(0,0);
    pad(combo,0); CHECK(replaySaves==3);
    pad(0,0); pad(B_L1,0);
    replay_controls_disconnect(); pad(combo,0); CHECK(replaySaves==3); pad(0,0);
    settings_set(settings_find("controls.menu_button"),2);
    pad(B_L3|B_R3,0); ticks+=500000000; pad(B_L3|B_R3,0);
    CHECK(portmenu_is_open() && replaySaves==3); pad(0,0); set_open(0);
    printf("replay menu: 100 held keys + 100 held pad samples, saves=3, accidental=0\n");
}
static void stream_menu_tests(void) {
    static Setting go={.id="display.stream_go",.category=SET_DISPLAY,.order=63,.type=SET_ACTION,.pref="",.apply=stream_action};
    settings_add(&go);
    set_open(1); set_tab(SET_DISPLAY);
    Setting *display[128]; int count=rows(SET_DISPLAY,display,128);
    for(int i=0;i<count;++i) if(display[i]==&go) sel=i;
    CHECK(current()==&go);
    portmenu_key(0x0D,0,0);
    for(int i=0;i<100;++i) portmenu_key(0x0D,1,i!=0);
    CHECK(streamActions==1);
    portmenu_key(0x0D,1,0); CHECK(streamActions==1); // held, even without repeat flag
    portmenu_key(0x0D,0,0); portmenu_key(0x0D,1,0); CHECK(streamActions==2);
    portmenu_key(0x0D,0,0);
    pad(0,0); for(int i=0;i<100;++i) pad(B_CROSS,0); CHECK(streamActions==3);
    pad(0,0); streamEditing=1; device=0;
    portmenu_key(0x0D,1,0); pad(B_CROSS,0); CHECK(streamActions==3); CHECK(device==0);
    CHECK(streamEditing);
    pad(B_CROSS|B_CIRCLE,0); CHECK(!streamEditing); CHECK(is_open);
    pad(B_CROSS|B_CIRCLE,0); CHECK(is_open); CHECK(streamActions==3); // sheet-closing hold
    pad(0,0); pad(B_CROSS,0); CHECK(streamActions==4);
    streamEditing=1; set_open(0); CHECK(!streamEditing); pad(0,0);
    printf("stream menu: 100 held keys + 100 held pad samples, actions=4, editor actions=0\n");
}
int main(int argc,char **argv) {
    (void)argc; (void)argv;
    @autoreleasepool {
        G=calloc(1,0x1000000);
        NSString *resources=NSBundle.mainBundle.resourcePath;
        CHECK(resource(0)!=nil);
        layout_tests(resources); shortcut_tests(); menu_tests(resources);
        replay_menu_tests();
        stream_menu_tests();
        guide_raster_tests();
        printf("guide: %d checks, %d failures\n",checks,failures);
        free(G);
        return failures!=0;
    }
}
