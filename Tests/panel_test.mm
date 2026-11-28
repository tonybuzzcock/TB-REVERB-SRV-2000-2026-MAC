// panel_test.mm  (macOS only)
// Loads the built CLAP, opens its panel through the CLAP GUI extension in an
// offscreen window, renders screenshots, drives the controls with synthetic
// mouse events, checks that edits reach the host as gesture/value events,
// tests the memories, and closes everything again.
//
//   panel_test <path to the .clap binary> <output dir for PNGs>

#import <Cocoa/Cocoa.h>

#include <clap/clap.h>

#include "Params.h"
#include "Editor.h"
#include "Memories.h"

#include <dlfcn.h>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <string>
#include <vector>
#include <algorithm>

static int failures = 0;
static void check (bool ok, const char* what)
{
    std::printf ("  %s  %s\n", ok ? "ok  " : "FAIL", what);
    if (! ok) ++failures;
}

static int flushRequests = 0;
static void hpRescan (const clap_host_t*, clap_param_rescan_flags) {}
static void hpClear (const clap_host_t*, clap_id, clap_param_clear_flags) {}
static void hpRequestFlush (const clap_host_t*) { ++flushRequests; }
static const clap_host_params_t hostParams = { hpRescan, hpClear, hpRequestFlush };
static const void* hGetExt (const clap_host_t*, const char* id) { return ! std::strcmp (id, CLAP_EXT_PARAMS) ? &hostParams : nullptr; }
static void hNoop (const clap_host_t*) {}
static const clap_host_t host = { CLAP_VERSION_INIT, nullptr, "panel_test", "TB", "", "1.0", hGetExt, hNoop, hNoop, hNoop };

struct OutEvents
{
    int values = 0, begins = 0, ends = 0;
    clap_output_events_t list;
    OutEvents() { list.ctx = this; list.try_push = &sPush; }
    static bool sPush (const clap_output_events_t* l, const clap_event_header_t* h)
    {
        OutEvents* o = (OutEvents*) l->ctx;
        if (h->type == CLAP_EVENT_PARAM_VALUE) ++o->values;
        if (h->type == CLAP_EVENT_PARAM_GESTURE_BEGIN) ++o->begins;
        if (h->type == CLAP_EVENT_PARAM_GESTURE_END) ++o->ends;
        return true;
    }
};
static uint32_t noEvents (const clap_input_events_t*) { return 0; }
static const clap_event_header_t* noGet (const clap_input_events_t*, uint32_t) { return nullptr; }

static NSData* renderPNG (NSView* v, const std::string& path)
{
    const NSRect b = [v bounds];
    NSBitmapImageRep* rep = [v bitmapImageRepForCachingDisplayInRect: b];
    [v cacheDisplayInRect: b toBitmapImageRep: rep];
    NSData* png = [rep representationUsingType: NSBitmapImageFileTypePNG properties: [NSDictionary dictionary]];
    [png writeToFile: [NSString stringWithUTF8String: path.c_str()] atomically: YES];
    std::printf ("  wrote %s (%lu bytes)\n", path.c_str(), (unsigned long) [png length]);
    return png;
}

static void mouse (NSWindow* w, NSView* v, NSEventType type, NSPoint panelPt, int clicks = 1)
{
    const NSPoint wp = [v convertPoint: panelPt toView: nil];
    NSEvent* e = [NSEvent mouseEventWithType: type location: wp modifierFlags: 0 timestamp: 0
                                windowNumber: [w windowNumber] context: nil eventNumber: 0
                                  clickCount: clicks pressure: 1.0f];
    if (type == NSEventTypeLeftMouseDown) [v mouseDown: e];
    else if (type == NSEventTypeLeftMouseDragged) [v mouseDragged: e];
    else [v mouseUp: e];
}
static void click (NSWindow* w, NSView* v, NSPoint pt, int clicks = 1)
{
    mouse (w, v, NSEventTypeLeftMouseDown, pt, clicks);
    mouse (w, v, NSEventTypeLeftMouseUp, pt, clicks);
}
static void pump (double secs) { [[NSRunLoop currentRunLoop] runUntilDate: [NSDate dateWithTimeIntervalSinceNow: secs]]; }

static double val (const clap_plugin_t* p, const clap_plugin_params_t* pp, int id)
{
    double v = -1; pp->get_value (p, (clap_id) id, &v); return v;
}

// One processing block, so queued panel edits reach the "host".
static void processBlock (const clap_plugin_t* p, OutEvents& out)
{
    std::vector<float> l (256, 0.0f), r (256, 0.0f), ol (256), orr (256);
    float* ins[2] = { &l[0], &r[0] };
    float* outs[2] = { &ol[0], &orr[0] };
    clap_audio_buffer_t ib; std::memset (&ib, 0, sizeof (ib)); ib.data32 = ins; ib.channel_count = 2;
    clap_audio_buffer_t ob; std::memset (&ob, 0, sizeof (ob)); ob.data32 = outs; ob.channel_count = 2;
    clap_input_events_t in = { nullptr, noEvents, noGet };
    clap_process_t pr; std::memset (&pr, 0, sizeof (pr));
    pr.steady_time = -1; pr.frames_count = 256;
    pr.audio_inputs = &ib; pr.audio_inputs_count = 1; pr.audio_outputs = &ob; pr.audio_outputs_count = 1;
    pr.in_events = &in; pr.out_events = &out.list;
    p->process (p, &pr);
}

// Play a sine through the plugin (so the input meter follows a real signal)
static void playSine (const clap_plugin_t* p, double amp, int blocks, std::vector<float>* keepL = nullptr, std::vector<float>* keepIn = nullptr)
{
    static double phase = 0.0;
    std::vector<float> l (256), r (256), ol (256), orr (256);
    for (int b = 0; b < blocks; ++b)
    {
        for (int i = 0; i < 256; ++i) { l[i] = r[i] = (float) (amp * std::sin (phase)); phase += 2.0 * 3.14159265358979 * 220.0 / 44100.0; }
        float* ins[2] = { &l[0], &r[0] };
        float* outs[2] = { &ol[0], &orr[0] };
        clap_audio_buffer_t ib; std::memset (&ib, 0, sizeof (ib)); ib.data32 = ins; ib.channel_count = 2;
        clap_audio_buffer_t ob; std::memset (&ob, 0, sizeof (ob)); ob.data32 = outs; ob.channel_count = 2;
        clap_input_events_t in = { nullptr, noEvents, noGet };
        OutEvents out;
        clap_process_t pr; std::memset (&pr, 0, sizeof (pr));
        pr.steady_time = -1; pr.frames_count = 256;
        pr.audio_inputs = &ib; pr.audio_inputs_count = 1; pr.audio_outputs = &ob; pr.audio_outputs_count = 1;
        pr.in_events = &in; pr.out_events = &out.list;
        p->process (p, &pr);
        if (keepL) keepL->insert (keepL->end(), ol.begin(), ol.end());
        if (keepIn) keepIn->insert (keepIn->end(), l.begin(), l.end());
    }
}

static void setParam (const clap_plugin_t* p, const clap_plugin_params_t* pp, int id, double v)
{
    clap_event_param_value_t ev; std::memset (&ev, 0, sizeof (ev));
    ev.header.size = sizeof (ev); ev.header.space_id = CLAP_CORE_EVENT_SPACE_ID; ev.header.type = CLAP_EVENT_PARAM_VALUE;
    ev.param_id = (clap_id) id; ev.value = v; ev.note_id = -1; ev.port_index = -1; ev.channel = -1; ev.key = -1;
    struct L { static uint32_t size (const clap_input_events_t*) { return 1; }
               static const clap_event_header_t* get (const clap_input_events_t* l, uint32_t) { return (const clap_event_header_t*) l->ctx; } };
    clap_input_events_t in = { &ev, L::size, L::get };
    OutEvents o; pp->flush (p, &in, &o.list);
}


static void click (NSWindow* w, NSView* v, CGFloat x, CGFloat y) { click (w, v, NSMakePoint (x, y)); }
static void drag (NSWindow* w, NSView* v, CGFloat x, CGFloat y, CGFloat dy)
{
    mouse (w, v, NSEventTypeLeftMouseDown, NSMakePoint (x, y));
    const int steps = 5;
    for (int k = 1; k <= steps; ++k) mouse (w, v, NSEventTypeLeftMouseDragged, NSMakePoint (x, y + dy * k / steps));
    mouse (w, v, NSEventTypeLeftMouseUp, NSMakePoint (x, y + dy));
}
static NSTextField* nameBox (NSView* panel)
{
    NSTextField* f = nil;
    for (NSView* sv in [panel subviews]) if ([sv isKindOfClass: [NSTextField class]]) f = (NSTextField*) sv;
    return f;
}
static bool fileHas (const std::string& path, const char* what)
{
    FILE* f = std::fopen (path.c_str(), "r");
    if (! f) return false;
    static char ln[8192];
    bool found = false;
    while (std::fgets (ln, sizeof (ln), f)) if (std::strstr (ln, what)) found = true;
    std::fclose (f);
    return found;
}

using namespace tbsrv;

static const clap_plugin_t* gp = nullptr;
static const clap_plugin_params_t* gpp = nullptr;

// The panel's 0..1 value of a parameter (the host sees choices and the memory number as themselves)
static bool plainIsReal (int id) { return kInfo[id].taper == tChoice || id == kMemory; }
static float nv (int id)
{
    double v = -1; gpp->get_value (gp, (clap_id) id, &v);
    return plainIsReal (id) ? (float) toNorm (id, v) : (float) v;
}
static void setNorm (int id, float v) { setParam (gp, gpp, id, plainIsReal (id) ? toReal (id, v) : (double) v); }
static double real (int id) { return toReal (id, nv (id)); }
static int mem() { return memoryNumber (nv (kMemory)); }

// One block of audio through the plugin
static void runBlock (std::vector<float>& a, std::vector<float>& b, std::vector<float>& oa, std::vector<float>& ob)
{
    float* ins[2] = { &a[0], &b[0] };
    float* outs[2] = { &oa[0], &ob[0] };
    clap_audio_buffer_t ib; std::memset (&ib, 0, sizeof (ib)); ib.data32 = ins; ib.channel_count = 2;
    clap_audio_buffer_t ob2; std::memset (&ob2, 0, sizeof (ob2)); ob2.data32 = outs; ob2.channel_count = 2;
    clap_input_events_t in = { nullptr, noEvents, noGet };
    OutEvents out;
    clap_process_t pr; std::memset (&pr, 0, sizeof (pr));
    pr.steady_time = -1; pr.frames_count = (uint32_t) a.size();
    pr.audio_inputs = &ib; pr.audio_inputs_count = 1; pr.audio_outputs = &ob2; pr.audio_outputs_count = 1;
    pr.in_events = &in; pr.out_events = &out.list;
    gp->process (gp, &pr);
}

// Control positions, as drawn by PanelView.mm
#define IN_KNOB    112, 172
#define BAL_KNOB   236, 172
#define B_MODE     104, 286
#define B_EQ       220, 286
#define B_FURTHER  336, 286
#define B_ROOMSIM  104, 342
#define B_WRITE    220, 342
#define B_INFINITE 336, 342
#define B_BYPASS   1012, 286
#define B_ADDON    302, 447
#define B_MONO     406, 447
#define B_STEREO   486, 447
#define READOUT    800, 447
#define DRAWER     142, 447
static CGFloat rockX (int k) { return 466.0 + 88.0 * k; }
static const CGFloat kRockUp = 282.0, kRockDown = 350.0;     // the halves' outer edges

static void rockUp (NSWindow* w, NSView* v, int k)   { click (w, v, rockX (k), kRockUp); }
static void rockDown (NSWindow* w, NSView* v, int k) { click (w, v, rockX (k), kRockDown); }

int main (int argc, char** argv)
{
    if (argc < 3) { std::printf ("usage: %s <clap binary> <png dir>\n", argv[0]); return 2; }
    setvbuf (stdout, 0, _IONBF, 0);
    NSAutoreleasePool* pool = [[NSAutoreleasePool alloc] init];
    [NSApplication sharedApplication];
    const std::string dir = argv[2];

    const std::string memFile = dir + "/test_memories/Memories.txt";
    setenv ("TBSRV_MEMORY_FILE", memFile.c_str(), 1);
    std::remove (memFile.c_str());

    void* lib = dlopen (argv[1], RTLD_NOW | RTLD_LOCAL);
    if (! lib) { std::printf ("dlopen failed: %s\n", dlerror()); return 1; }
    const clap_plugin_entry_t* entry = (const clap_plugin_entry_t*) dlsym (lib, "clap_entry");
    entry->init (argv[1]);
    const clap_plugin_factory_t* f = (const clap_plugin_factory_t*) entry->get_factory (CLAP_PLUGIN_FACTORY_ID);
    const clap_plugin_t* p = f->create_plugin (f, &host, f->get_plugin_descriptor (f, 0)->id);
    p->init (p);
    p->activate (p, 44100.0, 1, 4096);
    p->start_processing (p);
    gp = p;
    gpp = (const clap_plugin_params_t*) p->get_extension (p, CLAP_EXT_PARAMS);
    OutEvents ev;

    std::printf ("Panel\n");
    const clap_plugin_gui_t* gui = (const clap_plugin_gui_t*) p->get_extension (p, CLAP_EXT_GUI);
    check (gui && gui->is_api_supported (p, CLAP_WINDOW_API_COCOA, false), "supports an embedded Cocoa panel");
    uint32_t w = 0, h = 0;
    check (gui->create (p, CLAP_WINDOW_API_COCOA, false) && gui->get_size (p, &w, &h) && w == (uint32_t) kEditorWidth && h == (uint32_t) kEditorHeight, "panel size as declared (1100 x 494, as TB SDX-330)");
    NSWindow* win = [[NSWindow alloc] initWithContentRect: NSMakeRect (0, 0, w, h) styleMask: NSWindowStyleMaskBorderless
                                                  backing: NSBackingStoreBuffered defer: NO];
    NSView* parent = [win contentView];
    clap_window_t cw; cw.api = CLAP_WINDOW_API_COCOA; cw.cocoa = parent;
    check (gui->set_parent (p, &cw) && gui->show (p), "panel attaches to the host's view");
    check ([[parent subviews] count] == 1, "panel view added");
    NSView* panel = [[parent subviews] count] ? [[parent subviews] objectAtIndex: 0] : nil;
    if (! panel) return 1;
    NSData* pngIntro = renderPNG (panel, dir + "/panel_power_on.png");
    check ([pngIntro length] > 10000, "panel renders (power-on message)");
    [(id) panel performSelector: @selector (skipIntro)];
    renderPNG (panel, dir + "/panel_default.png");

    std::printf ("\nKnobs\n");
    {
        const int knobs[2] = { kInput, kBalance };
        const CGFloat kx[2] = { 112, 236 };
        bool all = true;
        for (int k = 0; k < 2; ++k)
        {
            for (int j = 0; j < 2; ++j) setNorm (knobs[j], 0.5f);
            processBlock (p, ev);
            ev.begins = ev.ends = ev.values = 0;
            drag (win, panel, kx[k], 172, -20.0);
            processBlock (p, ev);
            const float other = nv (knobs[1 - k]);
            if (std::fabs (nv (knobs[k]) - 0.6f) > 0.01f || other != 0.5f || ev.begins != 1 || ev.ends != 1 || ev.values < 1)
            { all = false; std::printf ("  knob %d: %.3f\n", knobs[k], nv (knobs[k])); }
        }
        check (all, "INPUT and BALANCE each turn on their own; the host gets gesture and value events");
        mouse (win, panel, NSEventTypeLeftMouseDown, NSMakePoint (BAL_KNOB), 2);
        mouse (win, panel, NSEventTypeLeftMouseUp, NSMakePoint (BAL_KNOB), 2);
        check (nv (kBalance) == defaultNorm (kBalance), "double-click resets a knob (BALANCE to fully REV)");
        setNorm (kInput, defaultNorm (kInput));
    }

    std::printf ("\nShift Button 1: memories\n");
    {
        check (mem() == 1, "starts on memory 1");
        rockUp (win, panel, 0);
        check (mem() == 2 && revSelIndex (nv (kRevSel)) == kPA, "up: 2 VOCAL II (P-A)");
        rockDown (win, panel, 0);
        rockDown (win, panel, 0);
        check (mem() == 99, "down from 1 wraps to 99");
        rockUp (win, panel, 0);
        for (int k = 0; k < 14; ++k) rockUp (win, panel, 0);
        check (mem() == 15 && modeIndex (nv (kMode)) == kModeNonLin, "15 NON LINEAR switches to the non-linear mode");
        pump (0.05);
        renderPNG (panel, dir + "/panel_memory_15.png");
        for (int k = 0; k < 12; ++k) rockDown (win, panel, 0);
        check (mem() == 3, "back to 3 LARGE HALL");
        drag (win, panel, rockX (0), kRockUp, -16.0);
        check (mem() == 6, "pressing the top half and dragging up two steps: 3 -> 6");
        drag (win, panel, rockX (0), kRockDown, 16.0);
        check (mem() == 3, "and the bottom half, dragged down: back to 3");
        pump (0.05);
        renderPNG (panel, dir + "/panel_memory_03.png");
    }

    std::printf ("\nShift Buttons 2-6: reverb parameters\n");
    {
        const double pd = real (kPreDly), rt = real (kRevTime), hf = real (kHfDamp);
        rockUp (win, panel, 1);
        check (real (kPreDly) == pd + 1, "2: PRE DELAY +1 ms");
        rockDown (win, panel, 2);
        check (std::fabs (real (kRevTime) - (rt - 0.1)) < 1e-6, "3: REV TIME -0.1 s");
        rockUp (win, panel, 3);
        check (std::fabs (real (kHfDamp) - (hf + 0.01)) < 1e-6, "4: HF DAMP +0.01");
        rockUp (win, panel, 4);
        check (revSelIndex (nv (kRevSel)) == kPA, "5: REV SEL H37 -> P-A");
        rockDown (win, panel, 4);
        rockDown (win, panel, 5);
        check (real (kRevOut) == 49, "6: OUTPUT 50 -> 49");
        // REV SEL down to R0.3 keeps the reverb time within its limit
        for (int k = 0; k < 14; ++k) rockDown (win, panel, 4);
        check (revSelIndex (nv (kRevSel)) == kR03 && real (kRevTime) <= 0.5, "R0.3: the reverb time falls to 0.5 s");
        pump (0.05);
        renderPNG (panel, dir + "/panel_basin_size.png");
        for (int k = 0; k < 12; ++k) rockUp (win, panel, 4);
        check (revSelIndex (nv (kRevSel)) == kH37, "and back up to H37");
        check (mem() == 3, "editing keeps the memory number");
        pump (0.05);
        renderPNG (panel, dir + "/panel_edited.png");
    }

    std::printf ("\nROOM SIMULATE\n");
    {
        click (win, panel, B_ROOMSIM);
        check (isOn (nv (kRoomSim)), "ROOM SIMULATE on");
        const float pd = nv (kPreDly);
        rockUp (win, panel, 1);
        check (nv (kPreDly) == pd, "while it's on, PRE DELAY can't be edited");
        rockUp (win, panel, 5);
        check (real (kRevOut) == 50, "but OUTPUT can");
        pump (0.05);
        renderPNG (panel, dir + "/panel_room_simulate.png");
        click (win, panel, B_ROOMSIM);
        const NaturalSettings n = roomSimulate (kH37);
        check (! isOn (nv (kRoomSim)) && real (kPreDly) == n.preDelay && std::fabs (real (kRevTime) - n.revTime) < 1e-6,
               "off again: its natural values stay, as on the unit");
    }

    std::printf ("\nNON LINEAR and DELAY modes\n");
    {
        click (win, panel, B_MODE);
        check (modeIndex (nv (kMode)) == kModeNonLin, "REVERB / NON LNR / DELAY: non-linear");
        const double g = real (kGate);
        rockUp (win, panel, 3);
        check (real (kGate) == g + 1, "4: GATE TIME +1 ms");
        rockDown (win, panel, 2);
        pump (0.05);
        renderPNG (panel, dir + "/panel_non_linear.png");
        click (win, panel, B_MODE);
        check (modeIndex (nv (kMode)) == kModeDelay, "then DELAY");
        const double dt = real (kDlyTime), fb = real (kDlyFb);
        rockUp (win, panel, 3);
        rockUp (win, panel, 1);
        check (real (kDlyTime) == dt + 1 && real (kDlyFb) == fb + 1, "4: DELAY TIME, 2: FEEDBACK");
        pump (0.05);
        renderPNG (panel, dir + "/panel_delay.png");
        click (win, panel, B_MODE);
        check (modeIndex (nv (kMode)) == kModeReverb, "and back to REVERB");
    }

    std::printf ("\nEQUALIZER and FURTHER LEVEL displays\n");
    {
        click (win, panel, B_EQ);
        rockUp (win, panel, 1);                  // filter: HI -> MID
        const double g = real (kRMidG);
        rockUp (win, panel, 4);
        check (real (kRMidG) == g + 1, "EQ: 2 selects MID, 5 boosts it 1 dB");
        const double q = real (kRMidQ);
        rockUp (win, panel, 2);
        check (std::fabs (real (kRMidQ) - (q + 0.1)) < 1e-6, "3: Q +0.1");
        pump (0.05);
        renderPNG (panel, dir + "/panel_eq.png");
        click (win, panel, B_FURTHER);
        const double rd = real (kRD);
        rockUp (win, panel, 1);
        check (real (kRD) == rd + 1, "FURTHER: 2 is RD");
        pump (0.05);
        renderPNG (panel, dir + "/panel_further.png");
        click (win, panel, B_FURTHER);
    }

    std::printf ("\nWRITE and naming\n");
    {
        click (win, panel, B_WRITE);
        rockUp (win, panel, 0);                  // 33 -> 34
        pump (0.05);
        renderPNG (panel, dir + "/panel_write.png");
        click (win, panel, B_WRITE);
        check (mem() == 34, "written to 34 (factory 1-32 stay as they are), now the current memory");
        check (fileHas (memFile, "mem 34:"), "the memory file holds 34");
        NSTextField* f = nameBox (panel);
        check (f != nil, "writing opens a box over the readout to name it");
        if (f)
        {
            [f setStringValue: @"BIG SNARE HALL"];
            pump (0.05);
            renderPNG (panel, dir + "/panel_naming.png");
            [f sendAction: [f action] to: [f target]];
            pump (0.2);
        }
        check (fileHas (memFile, "name 34: BIG SNARE HALL"), "Return saves the name");
        check (nameBox (panel) == nil, "and the box goes away");
        click (win, panel, READOUT);
        f = nameBox (panel);
        check (f != nil && [[f stringValue] isEqualToString: @"BIG SNARE HALL"], "clicking the readout opens the name to edit");
        if (f)
        {
            [f setStringValue: @"SOMETHING ELSE"];
            [(id) panel control: f textView: nil doCommandBySelector: @selector (cancelOperation:)];
            pump (0.2);
        }
        check (fileHas (memFile, "name 34: BIG SNARE HALL"), "Esc keeps the old name");
        rockUp (win, panel, 0);
        setNorm (kBypass, 1.0f);
        rockDown (win, panel, 0);
        check (mem() == 34 && real (kRD) == 6 + 0, "the written memory comes back with its edits");
        check (nv (kBypass) >= 0.5f, "recalling a memory leaves BYPASS alone");
        setNorm (kBypass, 0.0f);
        pump (0.05);
        renderPNG (panel, dir + "/panel_written.png");
    }

    std::printf ("\nINFINITE, ADD ON, BYPASS\n");
    {
        click (win, panel, B_INFINITE);
        check (isOn (nv (kInfinite)), "INFINITE on");
        click (win, panel, B_ADDON);
        check (isOn (nv (kAddOn)), "ADD ON (strip) on");
        pump (0.05);
        renderPNG (panel, dir + "/panel_infinite.png");
        click (win, panel, B_ADDON);
        click (win, panel, B_INFINITE);
        check (! isOn (nv (kInfinite)) && ! isOn (nv (kAddOn)), "both off again");
        click (win, panel, B_BYPASS);
        check (nv (kBypass) >= 0.5f, "BYPASS latches in");
        const int n = 22050;
        std::vector<float> a (n), b (n), oa (n), ob (n);
        for (int i = 0; i < n; ++i) { a[i] = (float) (0.3 * std::sin (0.031 * i)); b[i] = (float) (0.2 * std::sin (0.017 * i)); }
        runBlock (a, b, oa, ob);
        bool exact = true;
        for (int i = n / 2; i < n; ++i) if (oa[i] != a[i] || ob[i] != b[i]) exact = false;
        check (exact, "bypassed: the input comes out bit for bit");
        pump (0.1);
        renderPNG (panel, dir + "/panel_bypassed.png");
        click (win, panel, B_BYPASS);
        check (nv (kBypass) < 0.5f, "and out again");
    }

    std::printf ("\nMONO / STEREO\n");
    {
        check (isOn (nv (kStereo)), "powers on in STEREO (true stereo)");
        click (win, panel, B_MONO);
        check (! isOn (nv (kStereo)), "MONO: true mono");
        pump (0.05);
        renderPNG (panel, dir + "/panel_mono.png");
        const int n = 22050;
        std::vector<float> a (n), b (n, 0.0f), oa (n), ob (n);
        for (int i = 0; i < n; ++i) a[i] = (float) (0.3 * std::sin (0.031 * i));
        runBlock (a, b, oa, ob);
        runBlock (a, b, oa, ob);
        bool same = true;
        for (int i = 0; i < n; ++i) if (oa[i] != ob[i]) same = false;
        check (same, "MONO: both outputs the same, even with the input on the left only");
        click (win, panel, B_STEREO);
        check (isOn (nv (kStereo)), "STEREO again");
    }

    std::printf ("\nPARAMETERS drawer\n");
    {
        click (win, panel, DRAWER);
        pump (0.6);
        renderPNG (panel, dir + "/panel_drawer.png");
        const float p0 = nv (kPreDly);
        drag (win, panel, 255, 80, -20.0);           // REVERB: PRE DELAY
        check (std::fabs (nv (kPreDly) - (p0 + 0.1f)) < 0.01f, "the drawer's PRE DELAY knob turns it");
        const float d0 = nv (kDlyTime);
        drag (win, panel, 441, 172, -20.0);          // DELAY: DELAY TIME
        check (std::fabs (nv (kDlyTime) - (d0 + 0.1f)) < 0.01f, "the drawer's DELAY TIME knob turns it");
        const float lv = nv (kInput);
        drag (win, panel, IN_KNOB, -20.0);
        check (nv (kInput) == lv, "the drawer covers the face's controls");
        setNorm (kRoomSim, 1.0f);
        pump (0.1);
        renderPNG (panel, dir + "/panel_drawer_room_simulate.png");
        const float p1 = nv (kPreDly);
        drag (win, panel, 255, 80, -20.0);
        check (nv (kPreDly) == p1, "Room Simulate locks the drawer's reverb knobs too");
        setNorm (kRoomSim, 0.0f);
        click (win, panel, DRAWER);
        pump (0.6);
    }

    std::printf ("\nHost automation shows on the panel\n");
    {
        NSData* before = renderPNG (panel, dir + "/panel_before_host.png");
        setNorm (kBalance, 0.9f);
        setNorm (kRevSel, (float) toNorm (kRevSel, kPB));
        pump (0.3);
        NSData* after = renderPNG (panel, dir + "/panel_changed.png");
        check (! [after isEqualToData: before], "panel redraws after host changes");
        setNorm (kBalance, 0.5f);
    }

    std::printf ("\nLevel LEDs\n");
    {
        for (int guard = 0; guard < 120 && mem() != 21; ++guard)
        {
            if (mem() < 21) rockUp (win, panel, 0); else rockDown (win, panel, 0);
        }
        check (mem() == 21, "rockers reach 21 CONCERT HALL");
        NSData* quiet = renderPNG (panel, dir + "/panel_meter_off.png");
        const int n = 22050;
        std::vector<float> a (n), b (n), oa (n), ob (n);
        for (int i = 0; i < n; ++i) { a[i] = (float) (0.4 * std::sin (2.0 * 3.14159265358979 * 220.0 * i / 44100.0)); b[i] = a[i]; }
        runBlock (a, b, oa, ob);
        pump (0.3);
        NSData* lit = renderPNG (panel, dir + "/panel_showcase.png");
        check (! [lit isEqualToData: quiet], "the level LEDs light with the input");
    }

    std::printf ("\nClose\n");
    gui->destroy (p);
    check ([[parent subviews] count] == 0, "destroy removes the panel");
    check (gui->create (p, CLAP_WINDOW_API_COCOA, false) && gui->set_parent (p, &cw) && [[parent subviews] count] == 1, "reopens");
    gui->destroy (p);
    p->stop_processing (p);
    p->deactivate (p);
    p->destroy (p);
    entry->deinit();
    [win release];
    [pool release];
    dlclose (lib);
    (void) flushRequests;

    std::printf ("\n%s (%d failure%s)\n", failures ? "FAILED" : "ALL PANEL CHECKS PASSED", failures, failures == 1 ? "" : "s");
    return failures ? 1 : 0;
}
