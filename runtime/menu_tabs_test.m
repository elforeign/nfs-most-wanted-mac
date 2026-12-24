// Actual menu fixture: 4 sparse / 14 full; forced-true helper draws 14 sparse.
// The broken helper must fail both rendering and navigation checks.
#define main guide_fixture_main
#include "guide_test.m"
#undef main

#ifdef LAYOUT_CHECK
static void long_value(char *b, int n) {
    snprintf(b,n,"%s","Save the last 30 seconds of driving to Movies/NFSMW with the keyboard or controller shortcut once the replay buffer is ready");
}
static int layout_check(void) {
    Setting items[]={
#include "items.inc"
    };
    const char *expected[][2]={
#include "expected.inc"
    };
    G=calloc(1,0x1000000); ticks=1000000000;
    layer=(CAMetalLayer *)[CALayer layer]; layers(1); is_open=1;
    for (unsigned i=0;i<sizeof items/sizeof *items;i++) {
        Setting *s=&items[i];
        if (!strcmp(s->id,"display.replay_save")) s->value_text=long_value;
        settings_add(s);
    }
    // Match the published comparisons, including measurements of shared passes.
    static const char *const costs[][2]={
        {"graphics.grass","4 ms at 4K"}, {"graphics.antialiasing","2.1 ms"},
        {"graphics.hdr_output","108 to 89 fps"}, {"graphics.car_paint","no measurable"},
        {"graphics.particles","0.107 ms"}, {"graphics.tyre_spray","1.8 ms"}, {"graphics.rain_cover","112.3 fps"},
        {"graphics.raindrops","120 fps"}, {"graphics.mirror_size","no measurable"},
        {"graphics.mirror_detail","0.3 ms"}, {"graphics.mirror_msaa","9.2 ms"},
        {"graphics.hd_textures","no measurable"}, {"graphics.shadow_fit","0.2 ms"},
        {"graphics.world_streaming","150 MB"}, {"graphics.postfx","0.99 ms"},
        {"graphics.speed_blur","0.99 ms"}
    };
    int wrong=0, inaccessible=0, cost=0;
    for (unsigned j=0;j<sizeof expected/sizeof *expected;j++) {
        int count=0;
        for (int t=0;t<SET_NCATEGORIES;t++) {
            Setting *list[128]; int n=rows(t,list,128);
            for (int i=0;i<n;i++) if (!strcmp(list[i]->id,expected[j][0])) {
                Setting *s=list[i];
                count++;
                if (strcmp(settings_category_names[t],expected[j][1])) { fprintf(stderr,"misplaced %s\n",s->id); wrong++; }
                if (s->type==SET_INFO) {
                    if (!selectable(s)) inaccessible++;
                    else {
                        s->value_text=long_value;
                        activate(s);
                        CHECK(strstr(status,"once the replay buffer is ready")!=NULL);
                        status_until=0;
                        s->value_text=NULL;
                    }
                }
                for (size_t k=0;k<sizeof costs/sizeof *costs;k++)
                    if (!strcmp(s->id,costs[k][0]) && s->help && strstr(s->help,costs[k][1])) cost++;
            }
        }
        if (count != !!strcmp(expected[j][1],"-")) { fprintf(stderr,"count %s %d\n",expected[j][0],count); wrong++; }
    }
    for (int h=1080;h<=2160;h*=2) {
        layer.bounds=CGRectMake(0,0,h*16/9,h);
        for (int t=0;t<SET_NCATEGORIES;t++) {
            set_tab(t);
            device=2; xbox=1;
            CHECK(render());
            CHECK(tab_x[SET_NCATEGORIES]+48 < PW);
            device=2; xbox=0;
            CHECK(render());
            CHECK(tab_x[SET_NCATEGORIES]+48 < PW);
            device=0;
            CHECK(render());
            CHECK(CGRectContainsRect(layer.bounds,panel_layer.frame));
            const char *prefix=getenv("F10_TAB_SHOTS");
            if (h==1080 && prefix) {
                CGImageRef img=CGBitmapContextCreateImage(last_ctx);
                NSBitmapImageRep *rep=[[NSBitmapImageRep alloc] initWithCGImage:img];
                NSData *jpg=[rep representationUsingType:NSBitmapImageFileTypeJPEG properties:@{NSImageCompressionFactor:@0.78}];
                CHECK(jpg.length<500000);
                CHECK(([jpg writeToFile:[NSString stringWithFormat:@"%s-%02d.jpg",prefix,t+1] atomically:YES]));
                CGImageRelease(img);
            }
            Setting *list[128]; int n=rows(t,list,128);
            for (int i=0;i<n;i++) {
                Setting *s=list[i];
                if (h==1080 && prefix) printf("%s\t%s\t%s\n",settings_category_names[t],s->id,s->label);
                if (s->type==SET_HEADING) {
                    CHECK(!s->help || measure_line(s->label,(void *)fnt(1,11))+measure_line(s->help,(void *)fnt(0,12))<PW-80);
                    continue;
                }
                CHECK(measure_line(s->label,(void *)fnt(0,15))<VX-32);
                if (!s->help) continue;
                wrapped(last_ctx,s->help,32,PH-78,PW-64,34,fnt(0,13),c_dim);
            }
        }
    }
    printf("24 inaccessible=%d clipped=%d edge=%d\n25 costs=%d\n32 misplaced=%d\n",inaccessible,clipped,spill,cost,wrong);
    return inaccessible || clipped || spill || cost!=sizeof costs/sizeof *costs || wrong || failures;
}

int main(void) { @autoreleasepool { return layout_check(); } }
#else
static Setting fixtures[SET_NCATEGORIES];
static const int shown[] = {SET_PICTURE, SET_DISPLAY, SET_CONTROLS, SET_DIAGNOSTICS};

static void registry(int full) {
    for (int t = 0; t < SET_NCATEGORIES; ++t) {
        int visible = full;
        for (unsigned i = 0; i < sizeof shown / sizeof *shown; ++i) visible |= t == shown[i];
        fixtures[t].hidden = !visible;
    }
}
static int drawn_tabs(void) {
    [text_layouts removeAllObjects];
    CHECK(render());
    int count = 0;
    for (int t = 0; t < SET_NCATEGORIES; ++t) {
        NSString *name = [NSString stringWithUTF8String:settings_category_names[t]];
        int label = 0;
        for (NSArray *key in text_layouts) label |= [key[0] isEqualToString:name];
        CHECK(label == (tab_x[t + 1] > tab_x[t]));
        count += label;
    }
    return count;
}
static void key(unsigned code) {
    CHECK(portmenu_key((uint8_t)code, 1, 0));
    CHECK(portmenu_key((uint8_t)code, 0, 0));
}
static void pad_tab(uint32_t button) {
    uint32_t inject;
    portmenu_pad(button, 0, 0, 0, 0, 0, 0, 0, 0, 0, &inject);
    portmenu_pad(0, 0, 0, 0, 0, 0, 0, 0, 0, 0, &inject);
}
static void mouse(int kind, double x) {
    double f = fit_scale(layer.bounds.size), ox, oy;
    panel_origin(layer.bounds.size, f, &ox, &oy);
    CHECK(portmenu_mouse(kind, ox + x * f, oy + (TAB_Y + 5) * f, 0));
}

int main(void) {
    @autoreleasepool {
        G = calloc(1, 0x1000000); ticks = 1000000000;
        layer = [CAMetalLayer layer]; layer.bounds = CGRectMake(0, 0, PW + 24, PH + 24);
        layers(1); is_open = 1;
        guide_row.hidden = licences_row.hidden = shortcut_row.hidden = 1;
        for (int t = 0; t < SET_NCATEGORIES; ++t) {
            fixtures[t] = (Setting){.id = settings_category_names[t], .category = t,
                .label = "Fixture row", .help = "Fixture description", .type = SET_TOGGLE};
            settings_add(&fixtures[t]);
        }
        registry(1);
        int full = drawn_tabs();
        printf("full shown=%d expected=14\n", full); CHECK(full == 14);
        double old_mirror = (tab_x[SET_MIRROR] + tab_x[SET_MIRROR + 1]) / 2;
        for (int i = 0; i < SET_NCATEGORIES; ++i) { key(0x09); CHECK(tab == (i + 1) % SET_NCATEGORIES); }
        for (int i = 0; i < SET_NCATEGORIES; ++i) { key('Q'); CHECK(tab == (2 * SET_NCATEGORIES - 1 - i) % SET_NCATEGORIES); }
        registry(0);
        int sparse = drawn_tabs();
        printf("sparse shown=%d expected=4\n", sparse); CHECK(sparse == 4);
        for (int t = 0; t < SET_NCATEGORIES; ++t)
            if (fixtures[t].hidden) CHECK(tab_x[t] == tab_x[t + 1]);
        for (int i = 0; i < 4; ++i) { key(0x09); CHECK(tab == shown[(i + 1) % 4]); }
        CHECK(tab == SET_PICTURE);
        for (int i = 0; i < 4; ++i) { key('Q'); CHECK(tab == shown[(7 - i) % 4]); }
        key('E'); CHECK(tab == SET_DISPLAY);
        pad_tab(B_L1); CHECK(tab == SET_PICTURE);
        pad_tab(B_L1); CHECK(tab == SET_DIAGNOSTICS);
        pad_tab(B_R1); CHECK(tab == SET_PICTURE);
        CHECK(old_mirror > tab_x[SET_NCATEGORIES] && old_mirror < PW);
        mouse(0, old_mirror); CHECK(hover_tab == -1);
        mouse(1, old_mirror); CHECK(tab == SET_PICTURE);
        // Shown labels remain clickable after compaction.
        for (int i = 0; i < 4; ++i) {
            int t = shown[i];
            double x = (tab_x[t] + tab_x[t + 1]) / 2;
            mouse(0, x); CHECK(hover_tab == t);
            mouse(1, x); CHECK(tab == t);
        }
        // A registry change can hide a tab before the next raster updates bounds.
        for (int t = 0; t <= SET_NCATEGORIES; ++t) tab_x[t] = 0;
        tab_x[SET_WORLD] = 200; tab_x[SET_WORLD + 1] = 220;
        tab = SET_PICTURE;
        mouse(0, 210); CHECK(hover_tab == -1);
        mouse(1, 210); CHECK(tab == SET_PICTURE);
        set_open(0); tab = SET_AUDIO; set_open(1); CHECK(tab == SET_PICTURE);
        set_open(0); tab = SET_CONTROLS; set_open(1); CHECK(tab == SET_CONTROLS);
        // A heading with only hidden children does not make an empty page visible.
        static Setting child = {.id = "hidden-child", .category = SET_WORLD,
            .order = 1, .type = SET_TOGGLE, .hidden = 1};
        settings_add(&child);
        fixtures[SET_WORLD].hidden = 0; fixtures[SET_WORLD].type = SET_HEADING;
        CHECK(drawn_tabs() == 4);
        for (int t = 0; t < SET_NCATEGORIES; ++t) fixtures[t].hidden = t != SET_CONTROLS;
        CHECK(drawn_tabs() == 1);
        key(0x09); CHECK(tab == SET_CONTROLS);
        key('Q'); CHECK(tab == SET_CONTROLS);
        set_open(0); tab = SET_PICTURE; set_open(1); CHECK(tab == SET_CONTROLS);
        fixtures[SET_CONTROLS].hidden = 1;
        CHECK(drawn_tabs() == 0);
        set_open(0); set_open(1); CHECK(sel == -1);
        key(0x09); CHECK(tab == SET_CONTROLS && sel == -1);
        printf("menu tabs: %d checks, %d failures\n", checks, failures);
        free(G);
        return failures != 0;
    }
}
#endif
