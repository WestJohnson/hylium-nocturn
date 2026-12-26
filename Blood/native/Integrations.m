#import "Integrations.h"
#import "Board.h"
#import "Fleet.h"
#import "Backdrop.h"

static NSURL *kit(void) {
    return [NSBundle.mainBundle.resourceURL URLByAppendingPathComponent:@"Integrations" isDirectory:YES];
}
// The build generates JSON from the same hooks.py used on a server. Resolve
// the path at copy time, since the bundle may move after packaging.
NSString *integrationSnippet(NSString *source) {
    if ([source isEqual:@"claude"] || [source isEqual:@"cursor"]) {
        NSURL *file=[kit() URLByAppendingPathComponent:[source stringByAppendingString:@".json"]];
        NSString *text=[NSString stringWithContentsOfURL:file encoding:NSUTF8StringEncoding error:nil];
        NSString *path=[kit() URLByAppendingPathComponent:@"hooks.py"].path;
        if (!path.length || ![text containsString:@"__HYLIUM_HOOK__"]) return nil;
        NSString *quoted=[NSString stringWithFormat:@"'%@'",[path stringByReplacingOccurrencesOfString:@"'" withString:@"'\\''"]];
        NSData *data=[NSJSONSerialization dataWithJSONObject:quoted options:NSJSONWritingFragmentsAllowed|NSJSONWritingWithoutEscapingSlashes error:nil];
        NSString *json=[[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
        if (json.length<2) return nil;
        return [text stringByReplacingOccurrencesOfString:@"__HYLIUM_HOOK__" withString:[json substringWithRange:NSMakeRange(1,json.length-2)]];
    }
    NSURL *file=[kit() URLByAppendingPathComponent:@"examples.json"];
    NSData *data=[NSData dataWithContentsOfURL:file];
    NSDictionary *examples=data?[NSJSONSerialization JSONObjectWithData:data options:0 error:nil]:nil;
    return examples[source];
}

NSString *agentInstructions(void) {
    NSString *path=NSBundle.mainBundle.executablePath;
    if (!path.length) return nil;
    NSString *quoted=[path stringByReplacingOccurrencesOfString:@"'" withString:@"'\\''"];
    return [NSString stringWithFormat:@"Help me configure Hylium Nocturn. First run these read-only commands locally:\n"
        "'%@' --agent help\n'%@' --agent doctor\n"
        "Use --agent guide SOURCE for my requested integrations. Ask what I want if unclear. "
        "Preview each change with --agent plan and one JSON request on stdin, from the approved project folder. "
        "Explain the effect and get my approval before writes, connecting accounts or contacting servers. "
        "Use --agent apply DIGEST with the same JSON. Never send keys, conversations or config contents. "
        "Verify with doctor and real activity, report any restarts or sign-ins needed and give me the rollback request. "
        "An agent that needs to report its own status can use --agent guide custom.",quoted,quoted];
}

@interface ConnectView : NSView
@property(nonatomic) NSInteger theme;
@property(nonatomic) NSTextField *feedback;
@property(nonatomic) NSPasteboard *handoffBoard;
@end
@implementation ConnectView
- (BOOL)isFlipped {return YES;}
- (void)drawRect:(NSRect)rect {
    [themeInk(_theme,0) setFill]; NSRectFill(rect);
    [themeInk(_theme,2) setFill];
    for (int i=0;i<8;i++) [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(20,80+i*48,646,44) xRadius:8 yRadius:8] fill];
}
- (void)copyInstructions:(id)sender {
    (void)sender;
    NSString *text=agentInstructions();
    if (!text) { _feedback.stringValue=@"Setup instructions unavailable."; return; }
    NSPasteboard *destination=_handoffBoard ?: NSPasteboard.generalPasteboard;
    [destination clearContents];
    _feedback.stringValue=[destination setString:text forType:NSPasteboardTypeString]
        ? @"Copied. Paste into your agent and tell it what you want to connect."
        : @"Could not copy instructions. Open AGENT_SETUP.md in the kit.";
}
- (void)copySetup:(NSButton *)sender {
    NSString *source=sender.identifier;
    NSString *snippet=integrationSnippet(source);
    if (!snippet.length) { _feedback.stringValue=@"Kit unavailable. Rebuild Hylium Nocturn and try again.";return; }
    [NSPasteboard.generalPasteboard clearContents];
    if (![NSPasteboard.generalPasteboard setString:snippet forType:NSPasteboardTypeString]) {
        _feedback.stringValue=@"Could not copy. Open the kit for manual setup.";return;
    }
    if ([source isEqual:@"claude"]) _feedback.stringValue=@"Copied. Merge hooks into ~/.claude/settings.json and restart Claude Code.";
    else if ([source isEqual:@"cursor"]) _feedback.stringValue=@"Copied. Merge hooks into ~/.cursor/hooks.json and restart Cursor.";
    else _feedback.stringValue=[NSString stringWithFormat:@"Copied. Put %@ from the kit next to your code, then use the example.",[source isEqual:@"node"]?@"hylium.cjs":@"hylium.py"];
}
- (void)reveal:(id)sender {
    (void)sender;
    [NSWorkspace.sharedWorkspace activateFileViewerSelectingURLs:@[[kit() URLByAppendingPathComponent:@"INTEGRATIONS.md"]]];
}
- (void)done:(id)sender { (void)sender;[self.window.sheetParent endSheet:self.window]; }
- (void)cancelOperation:(id)sender {[self done:sender];}
- (NSTextField *)text:(NSString *)label x:(CGFloat)x y:(CGFloat)y width:(CGFloat)w size:(CGFloat)size color:(NSInteger)color {
    NSTextField *text=[NSTextField labelWithString:label];
    text.font=[NSFont systemFontOfSize:size weight:size>12?NSFontWeightSemibold:NSFontWeightRegular];
    text.textColor=themeInk(_theme,color);text.frame=NSMakeRect(x,y,w,size+8);
    [self addSubview:text];return text;
}
@end

NSPanel *integrationPanel(Board *board) {
    NSPanel *panel=[[NSPanel alloc] initWithContentRect:NSMakeRect(0,0,686,552) styleMask:NSWindowStyleMaskTitled backing:NSBackingStoreBuffered defer:YES];
    panel.title=@"Agent hub";panel.releasedWhenClosed=NO;
    ConnectView *v=[[ConnectView alloc] initWithFrame:panel.contentView.bounds];v.theme=board->theme;panel.contentView=v;
    NSTextField *title=[v text:@"Integrations" x:24 y:14 width:600 size:24 color:4];
    if (!board->theme) title.font=[NSFont fontWithName:@"Baskerville-SemiBold" size:25] ?: title.font;
    [v text:@"This Mac scans automatically. For a VPS, use the kit on that server and connect over SSH." x:24 y:49 width:640 size:12 color:5];
    NSArray *sources=@[@"openclaw",@"claude",@"cursor",@"crewai",@"langgraph",@"autogen",@"python",@"node"];
    NSArray *guides=@[@"Session index · reported state and context size",@"Recent sessions · add hooks for live status",@"Recent chats · add hooks for live status",@"Wrap a crew kickoff and report token usage",@"Track a graph invocation, sync or async",@"Watch an asynchronous agent or team run",@"Wrap a worker in a watch context",@"Wrap a worker in a callback · no npm packages"];
    for (NSInteger i=0;i<(NSInteger)sources.count;i++) {
        CGFloat y=80+48*i;
        NSString *src=sources[i];
        [v text:agentSource(src) x:34 y:y+13 width:113 size:13 color:4];
        [v text:guides[i] x:152 y:y+14 width:358 size:12 color:5];
        if (!i) {
            [v text:@"Automatic" x:553 y:y+13 width:102 size:13 color:7]; continue;
        }
        NSString *action=i<=2?@"Copy hooks":@"Copy example";
        NSButton *copy=[NSButton buttonWithTitle:action target:v action:@selector(copySetup:)];
        copy.identifier=src;copy.accessibilityLabel=[NSString stringWithFormat:@"%@ · %@",agentSource(src),action];
        copy.frame=NSMakeRect(515,y+6,139,32);[v addSubview:copy];
    }
    v.feedback=[v text:@"Let an AI agent guide setup, or copy a snippet above. Review changes before applying." x:24 y:471 width:640 size:12 color:5];
    NSButton *kitButton=[NSButton buttonWithTitle:@"Show kit & guide" target:v action:@selector(reveal:)];
    kitButton.frame=NSMakeRect(16,502,154,33);[v addSubview:kitButton];
    NSButton *handoff=[NSButton buttonWithTitle:@"Copy agent instructions" target:v action:@selector(copyInstructions:)];
    handoff.frame=NSMakeRect(175,502,212,33);
    handoff.toolTip=@"Copy a setup prompt for your AI agent. No settings or credentials are copied.";
    [v addSubview:handoff];
    NSButton *done=[NSButton buttonWithTitle:@"Done" target:v action:@selector(done:)];
    done.frame=NSMakeRect(568,502,103,33); done.keyEquivalent=@"\r";[v addSubview:done];return panel;
}
void showIntegrations(Board *board) {
    if (board.window && !board.window.attachedSheet) [board.window beginSheet:integrationPanel(board) completionHandler:nil];
}