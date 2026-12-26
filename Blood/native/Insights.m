#import "Board.h"
#import "Providers.h"
#import "Insights.h"


// Heading, primary reading, supporting facts, interpretation. The popover and
// the test entry point share these strings; neither consults a live store.
typedef NSArray<NSString *> *Detail;
#define F(...) [NSString stringWithFormat:__VA_ARGS__]
static NSString *number(I n) { return displayCount(n); }
static NSString *tokens(I n) { return n<0 ? @"Unavailable" : F(@"%@ %@",number(n),n==1?@"token":@"tokens"); }
static NSString *money(I n) { return n<0 ? @"Unavailable" : F(@"$%lld.%06lld",n/1000000,n%1000000); }
static NSString *stamp(I seconds) {
    time_t time=seconds; struct tm t; char buf[64];
    if (seconds<=0 || !localtime_r(&time,&t) || !strftime(buf,sizeof buf,"%Y-%m-%d  %H:%M:%S %Z",&t)) return @"—";
    return @(buf);
}
static NSString *day(I now,I index) {
    time_t time=now; struct tm t; char buf[32];
    if (now<=0 || !localtime_r(&time,&t)) return @"—";
    t.tm_mday+=(int)index-13; t.tm_hour=12; t.tm_isdst=-1;
    if (mktime(&t)==-1 || !strftime(buf,sizeof buf,"%Y-%m-%d",&t)) return @"—";
    return @(buf);
}
static NSString *period(I now,I index) {
    return index<0 ? F(@"%@  –  %@",day(now,0),day(now,13)) : day(now,index);
}
static I sum(const I *values,I count,I *known) {
    I total=0; *known=0;
    for (I i=0;i<count;i++) {
        if (values[i]==-2) total=-2;
        if (values[i]<0) continue;
        (*known)++;
        if (total>=0) total=values[i]>INT64_MAX-total ? -2 : total+values[i];
    }
    return *known || total==-2 ? total : -1;
}
static NSString *missing(I n,NSString *why,NSString *definition) {
    if (n==-2) why=@"The total exceeds the counter range.";
    return n<0 ? F(@"%@ %@",why,definition) : definition;
}
static NSString *scope(dashboard_State s) {
    NSString *name=s.source==1 ? @"Hermes" : s.source==2 ? @"Codex" : @"All sources";
    if (s.bot) name=[name stringByAppendingString:@" · selected bot"];
    if (!s.masked && s.project) name=[name stringByAppendingString:@" · selected project"];
    return name;
}

// Use the same scoped totals as the bars. Only per-source/day reporting
// coverage needs a pass over numeric records, and only on a click.
static Detail activity(Board *b,I event,I index) {
    dashboard_State s=b->s;
    if (event==42) {
        I count=MAX(0,MIN(60,b->nSamples)),known=0;
        I total=sum(b->samples,count,&known), sample=index+count-60;
        NSString *basis=F(@"All sources · %lld of %lld intervals comparable",known,count);
        NSString *rule=@"Only increases between matching session counters count. New sessions, resets and missing counters are skipped. Refresh intervals can vary.";
        if (index<0) return @[@"Live token increases",tokens(total),basis,missing(total,@"Two comparable readings are needed.",rule)];
        if (sample<0) return @[@"Live token increases",@"No sample yet",basis,@"The newest interval is on the right. Empty positions fill as new snapshots arrive."];
        I n=b->samples[sample];
        NSString *position=index==59 ? @"Latest refresh" : F(@"%lld refreshes before latest",59-index);
        return @[@"Live token increases",tokens(n),F(@"%@\n%@",position,basis),missing(n,@"No counters could be compared for this interval.",rule)];
    }
    if (b->totals.length<27*sizeof(I)) return nil;
    const I *totals=b->totals.bytes;
    Snapshot *d=b->snapshot;
    I count=0, reports=0, hermes=0, codex=0;
    if (d && (event==41 || index>0)) {
        const dashboard_Record *rows=d->records.bytes;
        for (NSUInteger i=0;i<d->records.length/sizeof(*rows);i++) {
            const dashboard_Record *r=rows+i;
            if ((s.source && r->source!=s.source) || (s.bot && r->bot!=s.bot) || (!s.masked && s.project && r->project!=s.project)) continue;
            if (event==40 ? r->source!=index : (index<0 ? r->day<0 || r->day>13 : r->day!=index)) continue;
            count++;
            if (r->tokens<0) continue;
            reports++;
            if (r->source==1) hermes++; else codex++;
        }
    }
    if (event==41) {
        I known=0, n=index<0 ? sum(totals+13,14,&known) : totals[13+index];
        NSString *facts=F(@"%@ · %@\n%lld of %lld sessions reporting · %lld Hermes, %lld Codex",period(s.now,index),scope(s),reports,count,hermes,codex);
        NSString *why=count ? @"None of these sessions reports a total." : @"No matching sessions started in this period.";
        return @[@"Sessions by local start date",tokens(n),facts,missing(n,why,@"Each session contributes its lifetime total to the date it started, including later activity. This is not daily consumption.")];
    }
    if (!index) { count=totals[12]; reports=totals[7]; }
    I n=totals[index==0 ? 6 : index==1 ? 9 : 11];
    NSString *why=count ? @"No usable lifetime counters were reported." : @"No matching sessions in this scope.";
    if ((index==1 && s.hermes<0) || (index==2 && s.codex<0) || (s.hermes<0 && s.codex<0)) why=@"Local session data is unavailable.";
    if (index && ((s.source && s.source!=index) || (s.bot && index==2))) why=@"The active scope excludes this source.";
    NSString *rule=@[@"Lifetime totals include sessions outside the chart dates. Search and status filters do not apply. These counters are not charges.",
        @"Lifetime input plus output, only when both are known. Cache and reasoning counters are not added again.",
        @"The lifetime total reported by each local thread. The daily usage chart uses a separate local Codex scan."][index];
    NSString *facts=F(@"%@ · %lld of %lld sessions reporting",scope(s),reports,count);
    if (!index) facts=F(@"%@\nHermes  %@   ·   Codex  %@",facts,number(totals[9]),number(totals[11]));
    return @[@[@"Reported tokens",@"Hermes · reported tokens",@"Codex · reported tokens"][index],tokens(n),facts,missing(n,why,rule)];
}

static Detail daily(Board *b,I event,I value) {
    if (event==44 && value==4) return @[@"Costs & limits",@"All local usage",@"Codex · local calendar days\nHermes · session lifetimes\nLimits · preferred accounts",
        @"Session filters do not apply here. Coverage and dates differ, so estimates cannot be added across providers. A dash means a reading is unavailable, not zero."];
    const I *a=b->account.length>=31*sizeof(I) ? b->account.bytes : NULL;
    I index=event==43 ? value : 13, now=b->s.now;
    NSString *date=period(now,index);
    NSString *title=event==43 ? @"Codex · daily tokens" : @[@"Codex · tokens today",@"Codex · standard API estimate",@"Codex · token breakdown",@"Codex · local usage"][value];
    if (!a || a[30]<=0 || a[30]<now-3600) {
        NSString *why=!a ? (b->s.paused ? @"Updates are paused. Refresh to load local counters." : @"Local counters have not loaded yet.") :
            @"No usable local Codex scan for this time zone in the last hour. A missing or expired scan does not imply zero use.";
        return @[title,@"Unavailable",date,why];
    }
    NSString *basis=F(@"%@ · local calendar\nlocal Codex scan  %@",date,stamp(a[30]));
    I known=0, n=index<0 ? sum(a+12,14,&known) : a[12+index];
    if (index<0) basis=F(@"%@\n%lld of 14 days reporting",basis,known);
    if (b->account.length>=32*sizeof(I) && a[31]) basis=[basis stringByAppendingString:@"\nPartial history · Some events could not be counted."];
    if (index!=13 || n<0) return @[title,tokens(n),basis,missing(n,@"No valid daily breakdown was recorded.",@"Input plus output used on these dates, across local Codex activity. Unlike session totals, this does not group by start date.")];
    NSString *facts=F(@"%@\nInput  %@   ·   Output  %@\nCached input  %@\nUncached input  %@",basis,number(a[26]),number(a[28]),number(a[27]),number(a[26]>=a[27] && a[27]>=0 ? a[26]-a[27] : -1));
    if (event==44 && value==1) return @[title,money(a[29]),facts,missing(a[29],@"Complete local model pricing is unavailable.",
        @"Standard rates per request, including applicable long-context rates above 272K input tokens. Excludes cache-write premiums, service tiers and discounts. Not an invoice.")];
    return @[title,tokens(n),facts,@"Input already includes cached tokens. Only input and output are added. Only retained token events count. Deleted history cannot be recovered. Session filters do not apply."];
}

static Detail metering(Board *b,I value) {
    Snapshot *d=b->snapshot;
    if (!d || b->s.hermes<0) return @[@"Hermes · all sessions",@"Unavailable",@"Local session meters",@"No readable Hermes session snapshot is available. Missing costs do not mean zero charges."];
    dashboard_Summary m; dashboard_State all={0};
    dashboard_measure(&all,d->records.bytes,d->records.length/sizeof(dashboard_Record),d->meters.bytes,d->meters.length/sizeof(dashboard_Meter),&m);
    checked();
    NSString *basis=F(@"%lld local sessions · %lld included in plan\n%lld estimates · %lld recorded costs",m.count,m.included,m.estimated,m.billed);
    if (value==4) return @[@"Hermes · all sessions",F(@"%lld sessions",m.count),F(@"%@\nInput  %@   ·   Output  %@",basis,number(m.input),number(m.output)),
        @"Lifetime counters across all local profiles. Included sessions are excluded from estimates. Recorded costs are independent and can overlap estimates. Do not add the two."];
    I amounts[]={m.estimate,m.actual,m.read,m.write,0,m.reasoning};
    I amount=amounts[value];
    NSString *name=@[@"API estimates",@"Recorded cost",@"Cache read",@"Cache write",@"",@"Reasoning"][value];
    NSString *rule=@[@"Estimated API cost in USD for sessions not marked as included. This is not a charge or a subscription total.",
        @"USD costs explicitly recorded by Hermes. They can overlap estimates and do not represent a complete provider invoice.",
        @"Tokens read from a prompt cache. This is a separate lifetime counter, not additional session tokens.",
        @"Tokens written to a prompt cache for reuse. This is a separate lifetime counter, not additional session tokens.",@"",
        @"Tokens the provider attributes to reasoning. They may overlap output and are not added to the session total."][value];
    return @[F(@"Hermes · %@",name),value<2 ? money(amount) : tokens(amount),basis,missing(amount,@"No qualifying session reported this value.",rule)];
}

static NSString *percent(I points) { return F(@"%lld.%02lld%%",points/100,points%100); }
static NSString *limitState(const I *a,I now) {
    if (!a || a[0]<0 || a[0]>10000 || a[1]<=0 || a[1]>now) return @"Unavailable";
    if (now-a[1]>1800 || (a[2]>0 && a[2]<=now)) return @"Stale reading";
    return F(@"%@ used",percent(a[0]));
}
static Detail limits(Board *b,I event,I value) {
    const I *a=b->account.length>=12*sizeof(I) ? b->account.bytes : NULL;
    I now=b->qa || b->s.paused ? b->s.now : time(NULL);
    NSString *rule=@"Signed-in Codex and Claude Code clients report account limits directly. The 5-hour and weekly limits are separate. Readings expire after 30 minutes or at reset, whichever comes first.";
    if (event==47 && value==2) return @[@"Subscription limits",@"Account usage",@"Codex and Claude · not project totals",rule];
    I provider=event==47 ? value : value/2;
    NSString *name=provider ? @"Claude" : @"Codex";
    if (event==47) {
        const I *p=a ? a+provider*6 : NULL;
        return @[F(@"%@ · subscription",name),@"Plan limits",F(@"5 hours  %@\nWeekly  %@",limitState(p,now),limitState(p ? p+3 : NULL,now)),rule];
    }
    NSString *title=F(@"%@ · %@",name,value%2 ? @"Weekly" : @"5 hours");
    const I *p=a ? a+value*3 : NULL;
    NSString *state=limitState(p,now);
    if (!p || [state isEqual:@"Unavailable"]) {
        I status=b->account.length>=34*sizeof(I)?a[32+provider]:0;
        NSString *why=status==3 ? @"This signed-in account did not report that window. It does not mean 0% usage." :
            status==2 ? @"Check your connection and sign in through the provider’s command-line client. Then refresh Hylium Nocturn." :
            status==1 ? @"Waiting for the signed-in client to return its plan readings." : @"Refresh to load limits. Local-only mode disables direct account checks.";
        return @[title,status==3?@"Not reported":status==1?@"Checking…":state,provider?@"Claude Code · get_usage":@"Codex · account rate limits",why];
    }
    NSString *facts=F(@"Captured  %@\nReset  %@",stamp(p[1]),p[2]>0 ? stamp(p[2]) : @"Not reported");
    if ([state isEqual:@"Stale reading"]) return @[title,state,F(@"Last reported  %@ used\n%@",percent(p[0]),facts),p[2]>0 && p[2]<=now ? @"The reported window has reset. A new reading is needed before showing current usage." : @"The reading is more than 30 minutes old. It cannot establish the remaining allowance."];
    return @[title,state,F(@"%@ remaining\n%@",percent(10000-p[0]),facts),rule];
}

static Detail column(Board *b,I value) {
    NSString *title=@[@"Agent & task",@"Project & model",@"Status",@"Time",@"Tokens"][value];
    NSString *description=@[@"Hermes shows the profile; Codex shows a nickname or role. A permitted session title appears below it. Otherwise the dashboard describes the activity.",
        @"Project is a folder name, not a full path. Model is the label recorded by the source. A dash means the label is unavailable.",
        @"Working uses a current lease or recent activity. Blocked, error and stale need attention. Open a session and click its status to see the evidence.",
        @"Elapsed starts at the working turn, or at session start if no turn time is known. Last seen measures time since the latest recorded activity.",
        @"Lifetime counters, not costs. Hermes adds input and output. Codex reports a thread total. Click a session’s token count in the inspector for exact numbers."][value];
    return @[title,F(@"%@ matching session%@",number(b->count),b->count==1?@"":@"s"),F(@"%@ · %@",scope(b->s),b->s.masked ? @"Privacy on" : @"Local metadata"),description];
}

static Detail session(Board *b,I event,I status) {
    Snapshot *d=b->snapshot; I index=b->s.selected;
    if (!d || index<0 || (NSUInteger)index>=d->records.length/sizeof(dashboard_Record)) return nil;
    const dashboard_Record r=((const dashboard_Record *)d->records.bytes)[index];
    BOOL hermes=r.source==1, working=status==1;
    NSString *source=hermes ? @"Hermes" : @"Codex";
    NSString *basis=F(@"%@ · started %@",source,stamp(r.started));
    if (event==49 || (event>=52 && event<=54)) {
        I field=event==49 ? 0 : event-51;
        NSString *title=@[@"Session title",@"Agent",@"Project",@"Model"][field];
        NSString *rule=@[hermes ? @"The permitted session title, or a generic subagent label. Message text is not used." : @"The local thread name, not the conversation or a message preview.",
            hermes ? @"The local Hermes profile that owns this session." : @"The agent nickname or role recorded on the thread. Codex is the fallback.",
            hermes ? @"The repository folder, or the working folder if unavailable. Only the folder name is shown." : @"The last folder of the thread’s working directory. Different paths can share a name.",
            @"The model label recorded for this session. It does not establish the pricing tier for each request."][field];
        // Never resolve a label, even a model, for a masked popover.
        if (b->s.masked) return @[title,@"Hidden",basis,F(@"Privacy is on. %@",rule)];
        if ((NSUInteger)index>=d->items.count) return nil;
        Metadata *m=d->items[index];
        NSString *label=field==0 ? m->task : field==1 ? m->agent : field==2 ? m->project : m->model;
        return @[title,label.length ? label : @"Unavailable",basis,label.length ? rule : F(@"No displayable label was provided. %@",rule)];
    }
    if (event==50) {
        if (status<1 || status>7) return nil;
        NSString *name=@[@"",@"Working",@"Blocked",@"Error",@"Stale",@"Idle",@"Finished",@"Unknown"][status];
        NSString *why=hermes ? @[@"",r.expires>b->s.now ? @"An active turn lease indicates work in progress." : @"Inferred from subagent activity within the five-minute freshness window.",
            @"The session ended with a blocked signal.",@"The session reported a failure.",@"The turn lease expired without a recorded end.",@"The session is open with no active turn.",@"The session ended or was archived.",@"Turn lease information is unavailable."][status] :
            @[@"",@"The latest turn is in progress and has recent activity within the ten-minute window.",@"The current goal was marked blocked.",@"The latest turn failed.",@"The in-progress turn has no activity in the ten-minute freshness window.",@"The latest turn was interrupted.",@"The turn or its current goal completed.",@"No usable turn status was recorded."][status];
        NSString *facts=F(@"Last activity  %@\n%@  %@",stamp(r.updated),hermes ? @"Lease expiry" : @"Turn start",stamp(hermes ? r.expires : r.turn));
        return @[F(@"%@ · status",source),name,facts,why];
    }
    if (event==51) {
        const dashboard_Record *rows=d->records.bytes; NSUInteger n=d->records.length/sizeof(*rows); I children=0;
        for (NSUInteger i=0;i<n;i++) if (rows[i].parent==index) children++;
        return @[@"Session family",F(@"%lld child session%@",children,children==1 ? @"" : @"s"),F(@"%@\nParent  %@",basis,r.parent>=0 && (NSUInteger)r.parent<n ? @"Available" : @"Not linked"),@"Only direct links in this local snapshot count. Each child has its own usage counters."];
    }
    if (event<=58) {
        I field=event-55;
        I times[]={r.started,r.updated,hermes && !working ? 0 : r.turn,working ? 0 : r.ended};
        NSString *title=@[@"Session start",@"Last activity",@"Turn start",hermes ? @"Session end" : @"Turn end"][field];
        NSString *rule=@[@"This local date places the session on the start-date chart. It does not date individual requests.",
            hermes ? @"The latest known activity, lease start, session start or session end." : @"The latest usable thread update, turn timestamp or activity marker.",
            hermes ? @"The lease acquisition time for a working turn. Without one, elapsed time falls back to session start." : @"When the most recent turn began. A thread can span multiple turns.",
            hermes ? @"The recorded session end. An open session may have no end time." : @"When the most recent turn ended, not when the entire thread closed."][field];
        I time=times[field]; NSString *facts=source;
        if (time>0 && time<=b->s.now) facts=F(@"%@ · %lld seconds before snapshot",source,b->s.now-time);
        if (time<=0) rule=F(@"%@ %@",field==3 && working ? @"Work is still in progress." : @"No applicable timestamp is available.",rule);
        return @[title,time>0 ? stamp(time) : @"Unavailable",facts,rule];
    }
    BOOL has=r.meter>0 && (NSUInteger)r.meter<=d->meters.length/sizeof(dashboard_Meter);
    const dashboard_Meter *m=has ? (const dashboard_Meter *)d->meters.bytes+r.meter-1 : NULL;
    if (event>=66) {
        BOOL estimate=event==66, included=m && m->included==1;
        I n=!m ? -1 : estimate ? m->estimate : m->actual;
        NSString *rule=!estimate ? @"USD cost recorded by the source. A missing amount is not a zero charge." : included ? @"Included in the plan. An API equivalent is for comparison only and is excluded from the Hermes estimates total." : @"The source’s estimated API price in USD, not a recorded charge.";
        return @[estimate ? (included ? @"API equivalent" : @"API estimate") : @"Recorded cost",money(n),basis,missing(n,@"No amount was reported.",rule)];
    }
    I values[]={r.tokens,r.input,r.output,r.calls,m ? m->cache_read : -1,m ? m->cache_write : -1,m ? m->reasoning : -1};
    I field=event-59,n=values[field];
    NSString *title=@[@"Total tokens",@"Input",@"Output",@"API calls",@"Cache read",@"Cache write",@"Reasoning"][field];
    NSString *rule=@[hermes ? @"Lifetime input plus output. Both counters are required. Cache and reasoning are not added separately." : @"The local thread’s lifetime token counter. It is independent of the daily local Codex scan.",
        @"Tokens supplied to the model across this session’s requests.",@"Tokens generated by the model across this session’s requests.",
        @"API requests reported for the session, not turns, messages or tool calls.",@"Tokens reused from a prompt cache. They are not added separately to the session total.",
        @"Tokens written to a prompt cache for reuse. They are not added separately to the session total.",@"Tokens attributed to reasoning. These can overlap output and are not added again."][field];
    NSString *why=hermes ? @"No usable session counter was reported." : @"The local thread record does not supply this counter.";
    if (event<=61) basis=F(@"%@\nInput  %@   ·   Output  %@   ·   Total  %@",basis,number(r.input),number(r.output),number(r.tokens));
    return @[title,field==3 && n>=0 ? F(@"%@ %@",number(n),n==1?@"call":@"calls") : tokens(n),basis,missing(n,why,rule)];
}

static Detail providerDetail(Board *b,I event,I value) {
    NSData *data=b->providers;
    if (data.length<sizeof(KeyUsage)) return nil;
    const KeyUsage *k=data.bytes;
    if (event==68) {
        if (!k->captured || value==0) return @[@"OpenRouter  /  Key usage",k->invalid?@"Check your snapshot":k->captured?@"Refresh the snapshot":@"Set up tracking",
            @"Review the copied command. Use your secret manager to supply OPENROUTER_API_KEY only to this command. Then press ⌘R.",
            @"The helper asks OpenRouter for this key’s usage once. The dashboard reads a local snapshot, never the key. Run again to update."];
        if (value<1 || value>6) return nil;
        I amounts[]={0,k->usage,k->daily,k->weekly,k->monthly,k->limit,k->remaining};
        NSString *label=@[@"",@"Key usage",@"Daily usage",@"Weekly usage",@"Monthly usage",@"Key limit",@"Remaining budget"][value];
        NSString *cycle=@[@"Not reported",@"Daily",@"Weekly",@"Monthly"][k->reset];
        return @[F(@"OpenRouter  /  %@",label),money(amounts[value]),
            F(@"%@%@\nLimit: %@  ·  Remaining: %@\nReset: %@",b->s.now-k->captured>3600?@"Stale · ":@"Synced ",stamp(k->captured),money(k->limit),money(k->remaining),cycle),
            @"One API key, not an account balance. Windows come from OpenRouter. This may overlap local activity; the two are never added together."];
    }
    if (value==-1) return @[@"Provider activity",F(@"%lld local stores",k->stores),F(@"Read %@  ·  %lld warnings",stamp(k->scanned),k->warnings),
        @"Hermes model records, or session totals only when no breakdown exists. Includes all profiles. Dashes mean no reading. Estimates can include plan usage and are not charges. Click a row for coverage."];
    const ProviderUsage *r=(const void *)(k+1);
    for (NSUInteger i=0;i<(data.length-sizeof(*k))/sizeof(*r);i++) {
        ProviderUsage p=r[i];if (p.provider!=value) continue;
        if (!p.rows) return @[@"OpenRouter  /  Local history",@"No attributed usage",@"No local record explicitly names OpenRouter.",@"A model name alone cannot identify who routed a call. Sync a key above to see reported spend outside this history."];
        return @[F(@"%@  /  Hermes",providerName(value)),tokens(p.tokens),
            F(@"Input %@  ·  Output %@\nAPI calls: %@ (%lld/%lld records)\nEstimate: %@ (%lld/%lld)\nActual: %@ (%lld/%lld)",number(p.input),number(p.output),number(p.calls),p.callRows,p.rows,money(p.estimate),p.estimates,p.rows,money(p.actual),p.actuals,p.rows),
            F(@"Token coverage: %lld/%lld records. Plan included: %lld. Estimates are equivalents, not additional charges.\nLast activity: %@",p.known,p.rows,p.included,stamp(p.last))];
    }
    return nil;
}
static Detail parts(Board *b,I event,I value) {
    Detail detail=nil;
    if (b && event>=40 && event<=69) {
        if ((event==40 && value>=0 && value<=2) || (event==41 && value>=-1 && value<14) || (event==42 && value>=-1 && value<60)) detail=activity(b,event,value);
        else if ((event==43 && value>=-1 && value<14) || (event==44 && value>=0 && value<=4)) detail=daily(b,event,value);
        else if (event==45 && value>=0 && value<=5) detail=metering(b,value);
        else if ((event==46 || event==47) && value>=0 && value<=(event==46 ? 3 : 2)) detail=limits(b,event,value);
        else if (event==48 && value>=0 && value<=4) detail=column(b,value);
        else if (event>=68) detail=providerDetail(b,event,value);
        else if (event>=49) detail=session(b,event,value);
    }
    if (!detail) return @[@"Details",@"Unavailable",@"No matching reading",@"Select a field in the current snapshot."];
    return [detail arrayByAddingObject:F(@"%@  %@",b->s.paused ? @"Paused at" : @"Snapshot",stamp(b->s.now))];
}
NSString *insightText(Board *board,I event,I value) {
    return [parts(board,event,value) componentsJoinedByString:@"\n"];
}

// One transient popover per board, with no global snapshot or text cache.

@interface InsightView : NSView @end
@implementation InsightView
- (BOOL)isFlipped { return YES; }
- (void)drawRect:(NSRect)rect { [ink(2) setFill]; NSRectFill(rect); }
@end
@interface InsightController : NSViewController <NSPopoverDelegate>
@property(nonatomic,weak) Board *owner;
@end
@implementation InsightController
- (void)copySync:(NSButton *)button {
    NSString *path=[NSBundle.mainBundle pathForResource:@"openrouter_sync" ofType:@"py"];
    if (!path || [path rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location!=NSNotFound) return;
    NSString *escaped=[path stringByReplacingOccurrencesOfString:@"'" withString:@"'\\''"];
    NSString *command=F(@"python3 -I -B '%@'",escaped);
    Board *board=self.owner;
    if (!board) return;
    if (board->qa) {board->qaInsight=command;return;}
    NSPasteboard *paste=NSPasteboard.generalPasteboard;[paste clearContents];
    button.title=[paste setString:command forType:NSPasteboardTypeString]?@"Command copied":@"Copy failed";
}
- (void)popoverDidClose:(NSNotification *)note {
    Board *board=self.owner;
    if (board && board->info==note.object) board->info=nil;
}
@end
void closeInsight(Board *board) {
    if (!board) return;
    [board->info close]; board->info=nil;
}
void showInsight(Board *board,I event,I value,NSRect anchor) {
    closeInsight(board);
    if (!board.window || NSIsEmptyRect(anchor)) return;
    Detail lines=parts(board,event,value);
    NSPopover *popover=[NSPopover new];
    popover.behavior=NSPopoverBehaviorTransient; popover.animates=NO;
    popover.appearance=board.effectiveAppearance;
    InsightController *controller=[InsightController new]; controller.owner=board;
    CGFloat width=368, y=16;
    InsightView *view=[[InsightView alloc] initWithFrame:NSMakeRect(0,0,width,1)];
    view.autoresizesSubviews=NO;
    const CGFloat sizes[]={12,19,13,13,11}, spacing[]={6,12,12,14,0};
    const I colors[]={6,4,4,5,5};
    for (NSUInteger i=0;i<lines.count;i++) {
        CGFloat w=width-36-(i==0 ? 28 : 0);
        NSTextField *label=[NSTextField wrappingLabelWithString:lines[i]];
        label.font=[NSFont monospacedDigitSystemFontOfSize:sizes[i] weight:i<2 ? NSFontWeightSemibold : NSFontWeightRegular];
        label.textColor=ink(colors[i]); label.preferredMaxLayoutWidth=w;
        CGFloat h=ceil([label.cell cellSizeForBounds:NSMakeRect(0,0,w,CGFLOAT_MAX)].height)+2;
        label.frame=NSMakeRect(18,y,w,h); [view addSubview:label]; y+=h+spacing[i];
        if (i==2) {
            NSBox *line=[[NSBox alloc] initWithFrame:NSMakeRect(18,y,width-36,1)];
            line.boxType=NSBoxCustom; line.borderWidth=0; line.fillColor=ink(3);
            [view addSubview:line]; y+=12;
        }
    }
    if (event==68 && value==0 && [NSBundle.mainBundle pathForResource:@"openrouter_sync" ofType:@"py"]) {
        NSButton *copy=[NSButton buttonWithTitle:@"Copy sync command" target:controller action:@selector(copySync:)];
        copy.frame=NSMakeRect(12,y,190,32);[view addSubview:copy];y+=38;
    }
    NSImage *icon=[NSImage imageWithSystemSymbolName:@"xmark" accessibilityDescription:@"Close details"];
    NSButton *close=[NSButton buttonWithImage:icon target:popover action:@selector(performClose:)];
    close.frame=NSMakeRect(width-40,11,26,26); close.bordered=NO; close.contentTintColor=ink(5);
    close.accessibilityLabel=@"Close details"; close.keyEquivalent=@"\033"; close.keyEquivalentModifierMask=0;
    [view addSubview:close]; [view setFrameSize:NSMakeSize(width,y+15)];
    controller.view=view; popover.contentViewController=controller; popover.delegate=controller;
    popover.contentSize=view.frame.size;
    NSRectEdge edge=event>=49 && event<=67 ? NSMinXEdge : NSMaxYEdge;
    // In render QA exercise the same content, without ordering a popover
    // window on the shared desktop.
    if (board->qa) {board->info=popover;return;}
    [popover showRelativeToRect:anchor ofView:board preferredEdge:edge];
    if (popover.shown) board->info=popover;
}
