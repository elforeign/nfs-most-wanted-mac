/* The retained FeOnlineGameRoom screen supplies its package, eight authored
 * slots, FE input and destruction. Only explicit LAN entry replaces its
 * online service notifications; ordinary online/startup paths pass through.
 * 005D0420 selects this package in states 8/10 (host/client); 005C7A60
 * constructs it, 005CC140 receives notifications, 005BEBE0 destroys it.
 * The FE engine queues push/pop through 005F71C0/005F71E0. */
#include "carbon_lan.h"
#include "settings.h"
#include <stdlib.h>

void portmenu_status(const char *,...);
static struct {
    CarbonLanLobby lobby;
    unsigned action,selected,race_started,finished,result_visible;
    uint32_t room,text,event;
    int loading,closing,left_frontend,main_requested;
    uint64_t deadline,draw_at,join_shot_at,ready_shot_at,return_at;
    int joined_shot;
} carbon_lan_menu;
static CarbonLanLobby proof_peer;

static void clm_proof_shot(const char *stage) {
    if(!proof_peer.state||!diag_on)return;
    uint64_t frame=perf_nframes+(!strcmp(stage,"results")?30:3);
    diag_shot_request(frame);
    diag_event("CARBON LAN capture %s frame=%llu",stage,(unsigned long long)frame);
}

static void clm_proof_tick(Cpu *c) {
    if(!proof_peer.state)return;
    carbon_lan_lobby_tick(c,&proof_peer);
    carbon_lan_session_script_peer(proof_peer.session);
    if(proof_peer.state==CARBON_LAN_BROWSE&&proof_peer.count) {
        const CarbonLanListing *row=proof_peer.rows;
        diag_event("CARBON LAN proof listing %016llX %016llX %08X %u %u",
            (unsigned long long)proof_peer.id,(unsigned long long)row->id,row->address,row->control_port,row->game_port);
        clm_proof_shot("discovery");
        carbon_lan_lobby_join(c,&proof_peer,0);
    }
    if(proof_peer.state==CARBON_LAN_ROOM&&!proof_peer.local_ready)
        carbon_lan_lobby_ready(&proof_peer,1);
    if(proof_peer.peer_phase>=CARBON_LAN_LOADED&&!proof_peer.race_phase) {
        proof_peer.race_phase=CARBON_LAN_LOADED;
        proof_peer.last_send=0;
    }
}

static uint32_t clm_call(Cpu *c,uint32_t fn,uint32_t self,int n,const uint32_t *a) {
    Cpu work=*c;work.esp-=256;work.ecx=self;return call_guest(&work,fn,n,a);
}
static uint32_t clm_hash(const char *name) {
    uint32_t hash=UINT32_MAX;for(;*name;++name)hash=hash*33+(unsigned char)*name;return hash;
}
static uint32_t clm_engine(void) {
    uint32_t wrapper=M32(0x00A97A78);return wrapper&&wrapper!=0xFFFFFF28u?M32(wrapper):0;
}
static void clm_push(Cpu *c,uint32_t engine,uint32_t name) {
    uint32_t mask=clm_call(c,0x00584160,M32(0x00A97A78),0,NULL),a[]={name,mask};
    clm_call(c,0x005F71C0,engine,2,a);
}

static const char *clm_package(uint32_t engine) {
    if(!engine||engine==0xFFFFFF28u)return "";
    unsigned limit=128;
    for(uint32_t p=M32(engine+0xE4);p&&limit--;p=M32(p+8))
        if(M32(p+0x20)&&M32(p+0x0C))return gptr(M32(p+0x0C));
    return "";
}

static void clm_observe_race(const CarbonLanLobby *l,uint32_t engine) {
    if(!diag_on)return;
    unsigned long long attempt=l->attempt,ids[]={l->id,l->peer.id};
    uint32_t event=carbon_lan_menu.event,info[2];
    int present=carbon_lan_session_racers(l->session,info);
    const char *package=clm_package(engine);
    if(present&&!carbon_lan_menu.race_started) {
        carbon_lan_menu.race_started=1;
        diag_event("CARBON LAN proof start %016llX %08X %016llX %016llX",attempt,event,ids[0],ids[1]);
        clm_proof_shot("race");
    }
    if(present&&carbon_lan_menu.race_started) {
        for(unsigned i=0;i<2;++i)if(!(carbon_lan_menu.finished&(1u<<i))&&M8(info[i]+0x46)) {
            carbon_lan_menu.finished|=1u<<i;
            int dnf=M8(info[i]+0x1C8)||M8(info[i]+0x1C9);
            diag_event("CARBON LAN proof finish %016llX %08X %016llX 1 %d",
                       attempt,event,ids[i],dnf);
            if(i==0)clm_proof_shot("host-finish");
            if(carbon_lan_menu.finished==3)clm_proof_shot("finishes");
        }
        if(!carbon_lan_menu.result_visible&&carbon_lan_menu.finished==3&&carbon_lan_session_results(l->session)&&
           (!strcmp(package,"FePostStages.fng")||!strcmp(package,"FePostRaceResults.fng"))) {
            carbon_lan_menu.result_visible=1;
            diag_event("CARBON LAN proof results %016llX %08X %s",attempt,event,package);
            clm_proof_shot("results");
            unsigned a=M32(info[0]+0x34),b=M32(info[1]+0x34);
            if((a==1&&b==2)||(a==2&&b==1))
                diag_event("CARBON LAN proof standings %016llX %08X %016llX %016llX",attempt,event,ids[b==1],ids[a==1]);
        }
    }
}
static void clm_request(unsigned action) {
    carbon_lan_menu.action=action;
    portmenu_status("Close settings to enter or leave the LAN room.");
}
void carbon_lan_menu_host(int value) {(void)value;clm_request(1);}
void carbon_lan_menu_browse(int value) {(void)value;clm_request(2);}
void carbon_lan_menu_leave(int value) {(void)value;clm_request(3);}
void carbon_lan_menu_status(char *buffer,int n) {
    snprintf(buffer,n,"%s",carbon_lan_menu.lobby.status[0]?carbon_lan_menu.lobby.status:"Offline - choose Host LAN or Browse LAN.");
}
int carbon_lan_menu_script_ready(const char *stage) {
    const CarbonLanLobby *l=&carbon_lan_menu.lobby;
    if(!diag_on||!carbon_lan_menu.room)return 0;
    if(!strcmp(stage,"listing"))return l->state==CARBON_LAN_BROWSE&&l->count;
    return !strcmp(stage,"joined")&&l->state==CARBON_LAN_ROOM&&l->agreed;
}
static void clm_text(Cpu *c,uint32_t package,uint32_t hash,const char *text) {
    uint32_t p=carbon_lan_menu.text;snprintf((char *)G+p+128,256,"%s",text);
    uint32_t a[]={package,hash,p+64,p+128};clm_call(c,0x005A0910,0,4,a);
}
static int clm_visible(Cpu *c,uint32_t package,uint32_t hash,int visible) {
    uint32_t object=clm_call(c,0x005983F0,0,1,&package);
    if(object)object=clm_call(c,0x005F3760,object,1,&hash);
    if(object)M32(object+0x1C)=(M32(object+0x1C)&~1u)|0x02400000u|!visible;
    return object!=0;
}
static void clm_draw(Cpu *c) {
    uint32_t room=carbon_lan_menu.room;if(!room||!carbon_lan_menu.text)return;
    CarbonLanLobby *l=&carbon_lan_menu.lobby;uint32_t package=M32(room+0xC);
    char text[256],name[40];
    clm_text(c,package,clm_hash("TITLE"),l->state==CARBON_LAN_BROWSE?"LAN GAMES":"LAN ROOM");
    /* Retained room ObjD: title subtitle group, two footer label groups,
     * race settings panel/header, and the three online-only footer actions. */
    clm_text(c,package,0xEE60FFCA,"LOCAL NETWORK");
    clm_text(c,package,0x666D40DF,l->state==CARBON_LAN_BROWSE?"JOIN":"READY");
    clm_text(c,package,0x59AF1946,l->state==CARBON_LAN_BROWSE?"JOIN":"READY");
    clm_visible(c,package,0x498C629C,0);
    clm_visible(c,package,0xFA1B25AA,0);
    clm_visible(c,package,0x1D4CB506,0);
    clm_visible(c,package,0x64035FE5,0);
    clm_visible(c,package,0xCFA78975,0);
    if(carbon_lan_menu.selected>=l->count)carbon_lan_menu.selected=0;
    for(unsigned i=0;i<8;++i) {
        int visible=l->state==CARBON_LAN_BROWSE?i<l->count:i<(l->peer.id?2u:1u);
        snprintf(name,sizeof name,"PLAYER_SLOT_%u",i+1);
        int slot=clm_visible(c,package,clm_hash(name),visible);
        if(!visible)continue;
        const CarbonLanListing *row=l->state==CARBON_LAN_BROWSE?&l->rows[i]:NULL;
        if(row) {
            snprintf(text,sizeof text,"%s%s",i==carbon_lan_menu.selected?"> ":"  ",row->name);
        } else snprintf(text,sizeof text,"%s / %s",i?l->peer.name:l->name,
             l->state==CARBON_LAN_ROOM?(i?(l->agreed?(l->remote_ready?"READY":"NOT READY"):"SYNCING"):
                                                     (l->local_ready?"READY":"NOT READY")):"WAITING");
        snprintf(name,sizeof name,"PLAYER%u",i+1);clm_text(c,package,clm_hash(name),text);
        if(diag_on&&slot&&row)diag_event("CARBON LAN proof listing %016llX %016llX %08X %u %u",
            (unsigned long long)l->id,(unsigned long long)row->id,row->address,row->control_port,row->game_port);
    }
    /* This is the room's existing status banner (005A9440). */
    uint32_t status=carbon_lan_menu.text+128;
    if(l->state==CARBON_LAN_ROOM&&!l->race_phase&&l->agreed&&!strncmp(l->status,"LAN room -",10))
        snprintf(gptr(status),256,"%s / %s",l->peer.name,l->remote_ready?"READY":"NOT READY");
    else snprintf(gptr(status),256,"%s",l->status);
    clm_call(c,0x005A9440,room,1,&status);
}
void carbon_lan_menu_construct(Cpu *c,void (*original)(Cpu *)) {
    uint32_t self=c->ecx;original(c);
    if(!carbon_lan_menu.loading)return;
    carbon_lan_menu.loading=0;carbon_lan_menu.room=self;carbon_lan_menu.draw_at=0;
    if(diag_on) {
        const CarbonLanLobby *l=&carbon_lan_menu.lobby;
        diag_event("CARBON LAN FeOnlineGameRoom constructed=%08X",self);
        diag_event("CARBON LAN proof open %s %016llX %08X %u %u",l->hosting?"host":"client",
            (unsigned long long)l->id,l->address,l->control_port,l->game_port);
    }
    clm_draw(c);
}
static uint32_t clm_release_room(void) {
    carbon_lan_menu.room=0;carbon_lan_menu.loading=carbon_lan_menu.closing=0;
    uint32_t text=carbon_lan_menu.text;
    carbon_lan_menu.text=0;
    if(diag_on)diag_event("CARBON LAN FeOnlineGameRoom closed");
    return text;
}
void carbon_lan_menu_destroy(Cpu *c,void (*original)(Cpu *)) {
    uint32_t text=0;
    if(c->ecx==carbon_lan_menu.room&&carbon_lan_menu.room) {
        if(!carbon_lan_menu.event)carbon_lan_lobby_close(c,&carbon_lan_menu.lobby);
        text=clm_release_room();
    }
    original(c);
    if(text)gfree(text);
}
void carbon_lan_menu_notification(Cpu *c,void (*original)(Cpu *)) {
    if(!carbon_lan_menu.room||c->ecx!=carbon_lan_menu.room){original(c);return;}
    CarbonLanLobby *l=&carbon_lan_menu.lobby;uint32_t event=arg(c,0);
    if(event==0x406415E3) { /* PAD_ACCEPT */
        if(l->state==CARBON_LAN_BROWSE)carbon_lan_lobby_join(c,l,carbon_lan_menu.selected);
        else if(l->state==CARBON_LAN_ROOM&&!(l->sent_ready&&l->agreed&&l->remote_ready))
            carbon_lan_lobby_ready(l,!l->local_ready);
        carbon_lan_menu.draw_at=0;
    } else if(event==0x911AB364&&!carbon_lan_menu.event) { /* PAD_BACK */
        /* Cancellation closes the invitation before queuing package removal. */
        carbon_lan_lobby_close(c,l);carbon_lan_menu.action=3;
    } else if(l->state==CARBON_LAN_BROWSE&&l->count) {
        if(event==0x72619778||event==0x911C0A4B) {
            unsigned step=event==0x72619778?l->count-1:1;
            carbon_lan_menu.selected=(carbon_lan_menu.selected+step)%l->count;
            carbon_lan_menu.draw_at=0;
        }
    }
    c->esp+=20;
}
/* Called from the existing Carbon Present provider after settings input. */
void carbon_lan_menu_tick(Cpu *c) {
    if(!carbon_lan_menu.action&&!carbon_lan_menu.room&&!carbon_lan_menu.loading&&!carbon_lan_menu.event)return;
    unsigned action=carbon_lan_menu.action;
    uint32_t engine=clm_engine();uint64_t now=host_ticks()/1000000;
    if(action==3) {
        carbon_lan_menu.action=0;
        if(carbon_lan_menu.event)return;  /* Native pause/results owns race exit. */
        carbon_lan_lobby_close(c,&carbon_lan_menu.lobby);
        carbon_lan_lobby_close(c,&proof_peer);
        carbon_lan_menu.event=0;
        if((carbon_lan_menu.room||carbon_lan_menu.loading)&&!carbon_lan_menu.closing&&engine) {
            carbon_lan_menu.closing=1;clm_call(c,0x005F71E0,engine,0,NULL);
        }
        return;
    }
    if(action) {
        carbon_lan_menu.action=0;
        if(diag_on)diag_event("CARBON LAN proof request %s",action==1?"host":"client");
        if(carbon_lan_menu.room||carbon_lan_menu.loading||M32(0x00A99BBC)!=3||!engine||M32(0x00A97B7C)) {
            portmenu_status("Choose LAN from the main menu after closing other screens.");return;
        }
        if(!carbon_lan_lobby_open(c,&carbon_lan_menu.lobby,settings_text("network.persona"),action==1)) {
            portmenu_status("%s",carbon_lan_menu.lobby.status);
            carbon_lan_lobby_close(c,&carbon_lan_menu.lobby);return;
        }
        uint32_t text=gmalloc_try(512);
        if(!text){carbon_lan_lobby_close(c,&carbon_lan_menu.lobby);return;}
        carbon_lan_menu.text=text;strcpy((char *)G+text,"FeOnlineGameRoom.fng");strcpy((char *)G+text+64,"%s");
        carbon_lan_menu.loading=1;carbon_lan_menu.closing=0;carbon_lan_menu.selected=0;carbon_lan_menu.deadline=now+10000;
        carbon_lan_menu.joined_shot=0;carbon_lan_menu.join_shot_at=carbon_lan_menu.ready_shot_at=0;
        clm_push(c,engine,text);
    }
    if(carbon_lan_menu.loading&&now>=carbon_lan_menu.deadline) {
        carbon_lan_menu.action=3;portmenu_status("The LAN room did not load.");return;
    }
    if(carbon_lan_menu.closing)return;
    CarbonLanLobby *l=&carbon_lan_menu.lobby;
    if(diag_on&&carbon_lan_menu.room&&l->hosting&&l->address==0x7F000001&&!proof_peer.state) {
        const char *proof=getenv("NFS_CARBON_LAN_TEST_PEER"),*real=getenv("NFS_LAN_REAL");
        if(proof&&!strcmp(proof,"1")&&(!real||strcmp(real,"1"))&&
           carbon_lan_lobby_open(c,&proof_peer,"Loopback Driver",0))
            diag_event("CARBON LAN proof scripted-peer %016llX %08X %u %u",
                (unsigned long long)proof_peer.id,proof_peer.address,proof_peer.control_port,proof_peer.game_port);
    }
    clm_proof_tick(c);
    carbon_lan_lobby_tick(c,l);
    if(proof_peer.state&&l->agreed&&!carbon_lan_menu.joined_shot) {
        if(!carbon_lan_menu.join_shot_at)carbon_lan_menu.join_shot_at=now+750;
        if(now>=carbon_lan_menu.join_shot_at) {
            carbon_lan_menu.joined_shot=1;
            clm_draw(c);clm_proof_shot("join");
        }
    }
    if(carbon_lan_menu.room&&!carbon_lan_menu.event&&l->state==CARBON_LAN_ROOM&&
       l->local_ready&&l->sent_ready&&l->remote_ready&&l->agreed&&
       (l->hosting||l->peer_phase>=CARBON_LAN_LOADING)) {
        if(proof_peer.state&&!carbon_lan_menu.ready_shot_at) {
            carbon_lan_menu.ready_shot_at=now;
            clm_draw(c);clm_proof_shot("ready");
        }
        if(proof_peer.state&&now-carbon_lan_menu.ready_shot_at<250)return;
        carbon_lan_menu.event=carbon_lan_session_launch(c,l->session);
        if(carbon_lan_menu.event) {
            l->race_phase=CARBON_LAN_LOADING;l->last_send=0;
            snprintf(l->status,sizeof l->status,"Loading LAN race...");
        }else {
            carbon_lan_lobby_ready(l,0);
            snprintf(l->status,sizeof l->status,"The LAN race could not load. Confirm to retry.");
        }
    }
    if(carbon_lan_menu.event) {
        clm_observe_race(l,engine);
        uint32_t flow=M32(0x00A99BBC);
        if(flow!=3)carbon_lan_menu.left_frontend=1;
        /* UnloadingFrontEnd can tear down the whole FE without the room's
         * individual destructor. Release its cached text after the unload. */
        if(flow>=5&&carbon_lan_menu.room&&!M32(0x00A97B7C)) {
            uint32_t text=clm_release_room();
            if(text)gfree(text);
        }
        if(flow==3&&carbon_lan_menu.left_frontend) {
            const char *package=clm_package(engine);
            int main_menu=!strcmp(package,"FeMainMenu.fng");
            if(!carbon_lan_menu.return_at)carbon_lan_menu.return_at=now;
            uint64_t elapsed=now-carbon_lan_menu.return_at;
            if(!main_menu&&elapsed<3000) {
                /* The disconnected online return can leave FE empty. Its
                 * engine is live again by flow 3. Queue the native main menu. */
                if(!*package&&engine&&engine!=0xFFFFFF28u&&!carbon_lan_menu.main_requested&&elapsed>=250) {
                    carbon_lan_menu.main_requested=1;
                    clm_push(c,engine,0x009D0298u); /* FeMainMenu.fng */
                }
                return;
            }
            if(main_menu&&carbon_lan_menu.result_visible) {
                diag_event("CARBON LAN proof continue %016llX %08X FeMainMenu.fng",
                           (unsigned long long)l->attempt,carbon_lan_menu.event);
                clm_proof_shot("continue");
            }
            carbon_lan_lobby_close(c,l);carbon_lan_lobby_close(c,&proof_peer);
            carbon_lan_menu.event=0;carbon_lan_menu.left_frontend=0;carbon_lan_menu.return_at=0;
            carbon_lan_menu.main_requested=0;
            carbon_lan_menu.race_started=carbon_lan_menu.finished=carbon_lan_menu.result_visible=0;
            return;
        }
        if(l->race_phase==CARBON_LAN_LOADING&&carbon_lan_session_loaded(l->session)) {
            l->race_phase=CARBON_LAN_LOADED;l->last_send=0;
            if(diag_on)diag_event("CARBON LAN world loaded event=%08X",carbon_lan_menu.event);
        }
        int peer_ready=l->peer_phase>=(l->hosting?CARBON_LAN_LOADED:CARBON_LAN_COUNTDOWN);
        if(!l->disconnected&&l->race_phase==CARBON_LAN_LOADED&&peer_ready&&carbon_lan_session_start(c,l->session)) {
            l->race_phase=CARBON_LAN_COUNTDOWN;l->last_send=0;
            if(diag_on)diag_event("CARBON LAN countdown event=%08X",carbon_lan_menu.event);
        }
        if(flow!=3)return;
    }
    if(!carbon_lan_menu.draw_at||now-carbon_lan_menu.draw_at>=250) {
        clm_draw(c);carbon_lan_menu.draw_at=now;
        if(diag_on&&carbon_lan_menu.lobby.state==CARBON_LAN_ROOM)
            diag_event("CARBON LAN room personas=%s/%s ready=%d/%d agreed=%d",
                       carbon_lan_menu.lobby.name,carbon_lan_menu.lobby.peer.name,
                       carbon_lan_menu.lobby.local_ready,carbon_lan_menu.lobby.remote_ready,carbon_lan_menu.lobby.agreed);
    }
}
